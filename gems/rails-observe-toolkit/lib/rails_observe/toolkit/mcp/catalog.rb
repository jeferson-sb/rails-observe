module RailsObserve
  module Toolkit
    module Mcp
      # One tool: what an agent is told about it, the arguments it accepts, and what it does. Nothing here takes a
      # query, a path or a command from the agent; each tool is a fixed question with a few bounded parameters.
      ToolSpec = Data.define(:name, :description, :properties, :required, :handler)

      # What a tool handler works with: the settings, adapters for this call only, and the time.
      ToolContext = Data.define(:config, :backends, :now)

      # The whole tool surface of the MCP server (ADR 0003: only queries, only reads).
      module Catalog
        EXCEPTION_SOURCES = %w[traces logs sentry].freeze
        WINDOW = { type: "string", description: "How far back to look, ending now: a number and a unit (90s, 15m, 2h; at most 6h). Default 1h." }.freeze
        SERVICE = { type: "string", description: "Service name. Defaults to the one in the settings." }.freeze
        RELEASE = { type: "string", description: "Only requests served by this release (see list_releases)." }.freeze
        ENDPOINT = { type: "string", description: "An endpoint such as \"POST /orders\"." }.freeze
        MIN_DURATION = { type: "number", description: "Only requests at least this slow, in milliseconds. Use it to look at the slow ones." }.freeze

        def self.tools
          [ list_releases, slowest_endpoints, compare_releases, self_time_breakdown, repeated_queries, explain_exceptions ]
        end

        def self.list_releases
          ToolSpec.new(
            name: "list_releases",
            description: "List the releases (versions of the app) that served requests in a time window, oldest first, with when each first appeared. " \
              "Call this first to learn which release names exist before comparing or filtering by release.",
            properties: { window: WINDOW, service: SERVICE }, required: [],
            handler: lambda { |arguments, context|
              window = window_for(arguments, context)
              service = service_for(arguments, context)
              deploys = context.backends.metrics.list_deploys(window: window, service: service)
              result = context.config.redaction_policy.value(deploys.map { |deploy| Cli::Formatter.deploy_hash(deploy) })
              Envelope.build(command: "list_releases", window: window, service: service, result: result)
            }
          )
        end

        def self.slowest_endpoints
          ToolSpec.new(
            name: "slowest_endpoints",
            description: "Rank endpoints by how slow they typically are (the median of the per-step p95), with throughput and error rate. " \
              "Start here to find where latency is. Each finding cites the queries behind it; `limits` says what could not be checked.",
            properties: { window: WINDOW, service: SERVICE, release: RELEASE, limit: { type: "integer", description: "How many endpoints (1 to 20). Default 5." },
                          percentile: { type: "number", description: "Latency percentile between 0 and 1, exclusive. Default 0.95." } },
            required: [],
            handler: lambda { |arguments, context|
              report = Analyzers::SlowestEndpoints.new(metrics: context.backends.metrics).call(
                window: window_for(arguments, context), service: service_for(arguments, context), release: arguments.string(:release),
                limit: arguments.integer(:limit, default: 5, range: 1..20), percentile: arguments.number(:percentile, default: 0.95, range: 0.01..0.99)
              )
              report_envelope("slowest_endpoints", arguments, context, report)
            }
          )
        end

        def self.compare_releases
          ToolSpec.new(
            name: "compare_releases",
            description: "Compare each endpoint's latency and error rate between two releases and report what got slower, faster or started failing. " \
              "By default compares the two newest releases in the window. Use it to test whether a deploy caused a problem.",
            properties: { window: WINDOW, service: SERVICE, endpoint: ENDPOINT,
                          before: { type: "string", description: "The older release. Default: the second newest." },
                          after: { type: "string", description: "The newer release. Default: the newest." } },
            required: [],
            handler: lambda { |arguments, context|
              report = Analyzers::DeployComparison.new(metrics: context.backends.metrics).call(
                window: window_for(arguments, context), service: service_for(arguments, context),
                endpoint: arguments.string(:endpoint), before: arguments.string(:before), after: arguments.string(:after)
              )
              report_envelope("compare_releases", arguments, context, report)
            }
          )
        end

        def self.self_time_breakdown
          ToolSpec.new(
            name: "self_time_breakdown",
            description: "Show where an endpoint's time goes: it samples matching traces and attributes time to the spans that spend it themselves, " \
              "not to the work they wait on. Pass min_duration_ms to examine the slow requests.",
            properties: { endpoint: ENDPOINT, window: WINDOW, service: SERVICE, release: RELEASE, min_duration_ms: MIN_DURATION,
                          sample: { type: "integer", description: "Traces to examine (1 to 20). Default 5." } },
            required: [ "endpoint" ],
            handler: lambda { |arguments, context|
              report = Analyzers::SelfTime.new(traces: context.backends.traces).for_endpoint(
                window: window_for(arguments, context), endpoint: arguments.string(:endpoint, required: true), service: service_for(arguments, context),
                release: arguments.string(:release), min_duration_ms: arguments.number(:min_duration_ms, range: 0..3_600_000), sample: arguments.integer(:sample, default: 5, range: 1..20)
              )
              report_envelope("self_time_breakdown", arguments, context, report)
            }
          )
        end

        def self.repeated_queries
          ToolSpec.new(
            name: "repeated_queries",
            description: "Find SQL statements that run many times within one request of an endpoint, typical of a query inside a loop (an N+1). " \
              "Statements are shown with their values removed.",
            properties: { endpoint: ENDPOINT, window: WINDOW, service: SERVICE, release: RELEASE, min_duration_ms: MIN_DURATION,
                          sample: { type: "integer", description: "Traces to examine (1 to 20). Default 5." },
                          threshold: { type: "integer", description: "Runs per request that count as repeated (2 to 1000). Default 5." } },
            required: [ "endpoint" ],
            handler: lambda { |arguments, context|
              report = Analyzers::RepeatedQueries.new(traces: context.backends.traces).for_endpoint(
                window: window_for(arguments, context), endpoint: arguments.string(:endpoint, required: true), service: service_for(arguments, context),
                release: arguments.string(:release), min_duration_ms: arguments.number(:min_duration_ms, range: 0..3_600_000),
                sample: arguments.integer(:sample, default: 5, range: 1..20), threshold: arguments.integer(:threshold, default: 5, range: 2..1000)
              )
              report_envelope("repeated_queries", arguments, context, report)
            }
          )
        end

        def self.explain_exceptions
          ToolSpec.new(
            name: "explain_exceptions",
            description: "Explain failing requests: group the exceptions recorded on failed requests, find the line of the app's own code where each starts, " \
              "and, when a source checkout is configured, show that code, who last changed it and the file's recent history. " \
              "Exception messages are cleaned of obvious personal data. Pass trace_id to explain one trace. " \
              "By default exceptions come from failed requests in the traces; source \"logs\" reads the app's exception.reported events instead (needs a logs backend), and source \"sentry\" reads Sentry's most frequent unresolved issues (needs Sentry).",
            properties: { window: WINDOW, service: SERVICE, endpoint: ENDPOINT, release: RELEASE,
                          source: { type: "string", enum: EXCEPTION_SOURCES, description: "Where exceptions are read from: traces (default, failed requests), logs (exception.reported events) or sentry (its unresolved issues)." },
                          trace_id: { type: "string", description: "Explain this one trace instead of searching for failed requests. Traces only." },
                          sample: { type: "integer", description: "Failed requests (traces) to examine, 1 to 20, default 10; for logs, events to read, 1 to 200, default 100; for sentry, issues to read, 1 to 20, default 5." },
                          limit: { type: "integer", description: "Most distinct exceptions to list (1 to 10). Default 5." } },
            required: [],
            handler: lambda { |arguments, context|
              report = explain_report(arguments, context)
              report_envelope("explain_exceptions", arguments, context, report)
            }
          )
        end

        def self.explain_report(arguments, context)
          source = arguments.string(:source) || "traces"
          raise InvalidQuery, "source must be one of #{EXCEPTION_SOURCES.join(', ')}" unless EXCEPTION_SOURCES.include?(source)

          return explain_from_logs(arguments, context) if source == "logs"
          return explain_from_sentry(arguments, context) if source == "sentry"

          explain_from_traces(arguments, context)
        end

        def self.explain_from_traces(arguments, context)
          explainer = Analyzers::ExplainExceptions.new(traces: context.backends.traces, source: context.backends.source, path_prefix: context.config.source_path_prefix)
          trace_id = arguments.string(:trace_id)
          return explainer.for_trace(context.backends.traces.get_trace(trace_id)) if trace_id

          explainer.for_endpoint(
            window: window_for(arguments, context), service: service_for(arguments, context), endpoint: arguments.string(:endpoint), release: arguments.string(:release),
            sample: arguments.integer(:sample, default: 10, range: 1..20), limit: arguments.integer(:limit, default: 5, range: 1..10)
          )
        end

        # Events have no endpoint to filter by and no trace to fetch, so those two arguments are refused rather than quietly ignored.
        def self.explain_from_logs(arguments, context)
          raise InvalidQuery, "trace_id and endpoint work only with source traces" if arguments.string(:trace_id) || arguments.string(:endpoint)

          explainer = Analyzers::ExplainExceptions.new(logs: context.backends.logs, source: context.backends.source, path_prefix: context.config.source_path_prefix)
          explainer.for_logs(
            window: window_for(arguments, context), service: service_for(arguments, context), release: arguments.string(:release),
            sample: arguments.integer(:sample, default: 100, range: 1..200), limit: arguments.integer(:limit, default: 5, range: 1..10)
          )
        end

        def self.explain_from_sentry(arguments, context)
          raise InvalidQuery, "trace_id and endpoint work only with source traces" if arguments.string(:trace_id) || arguments.string(:endpoint)

          explainer = Analyzers::ExplainExceptions.new(errors: context.backends.errors, source: context.backends.source, path_prefix: context.config.source_path_prefix)
          explainer.for_issues(
            window: window_for(arguments, context), release: arguments.string(:release),
            sample: arguments.integer(:sample, default: 5, range: 1..20), limit: arguments.integer(:limit, default: 5, range: 1..10)
          )
        end

        def self.window_for(arguments, context)
          Transport::TimeWindow.last(Cli::Duration.parse(arguments.string(:window) || "1h"), now: context.now)
        end

        def self.service_for(arguments, context)
          arguments.string(:service) || context.config.service
        end

        # Every report an agent receives is redacted here, the one place the server returns one.
        def self.report_envelope(command, arguments, context, report)
          redacted = context.config.redaction_policy.report(report)
          Envelope.build(command: command, window: window_for(arguments, context), service: service_for(arguments, context), result: redacted.to_h)
        end
        private_class_method :window_for, :service_for, :report_envelope, :explain_report, :explain_from_traces, :explain_from_logs, :explain_from_sentry
      end
    end
  end
end
