module RailsObserve
  module Toolkit
    module Cli
      module Commands
        # Checks the backends and, more usefully, the data in them: a backend that answers can still hold
        # telemetry the analyzers cannot use (no release label, SQL values leaking, no span metrics).
        class Doctor < Base
          NAME = "doctor".freeze
          USAGE = "doctor [options]".freeze
          SUMMARY = "Check that the backends are reachable and that the telemetry has what the analyzers need.".freeze
          COMMON_OPTIONS = %i[json].freeze
          TRACE_LOOKBACK = 3600
          UNUSABLE = %i[unreachable unconfigured].freeze
          SYMBOLS = { ok: "ok", warn: "warn", fail: "FAIL", skip: "skip" }.freeze

          Check = Data.define(:name, :status, :detail)

          private
            def add_options(parser, options)
              parser.on("--wait SECONDS", Integer, "wait up to this long for a backend to report ready (default 0)") { |value| options[:wait] = value }
            end

            def execute(options, _arguments)
              policy = context.config.redaction_policy
              checks = run_checks(options.fetch(:wait, 0)).map { |check| check.with(detail: policy.text(check.detail)) }
              context.out.puts(options[:json] ? json(checks) : text(checks))
              checks.any? { |check| check.status == :fail } ? 1 : 0
            end

            def run_checks(wait)
              checks = [ Check.new("config", :ok, config_detail) ]
              prometheus = readiness(checks, "prometheus", context.backends.prometheus_configured?, wait) { context.backends.prometheus_client }
              tempo = readiness(checks, "tempo", context.backends.tempo_configured?, wait) { context.backends.tempo_client }
              checks.concat(UNUSABLE.include?(prometheus) ? [ skipped("span metrics", "prometheus is #{prometheus}") ] : span_metric_checks)
              checks.concat(UNUSABLE.include?(tempo) ? [ skipped("traces", "tempo is #{tempo}") ] : trace_checks)
              checks.concat(log_checks_for(checks, wait)) if context.backends.loki_configured?
              checks.concat(error_checks) if context.backends.sentry_configured?
              checks << source_check
              checks << skipped("credentials", "whether the tokens are read-only cannot be checked from here; use read-only tokens (ADR 0003)")
            end

            # Logs are optional: these checks run only when Loki is configured.
            def log_checks_for(checks, wait)
              loki = readiness(checks, "loki", true, wait) { context.backends.loki_client }
              return [ skipped("logs", "loki is #{loki}") ] if UNUSABLE.include?(loki)

              log_checks
            end

            # Sentry has no readiness endpoint, so the check is the real request: can the token list issues?
            def error_checks
              window = Transport::TimeWindow.last(TRACE_LOOKBACK, now: context.now)
              issues = context.backends.errors.list_issues(window: window, limit: 1)
              return [ Check.new("sentry", :ok, "reachable; no unresolved issues had events in the last hour") ] if issues.empty?

              [ Check.new("sentry", :ok, "reachable; found #{issues.first.short_id}: #{issues.first.title[0, 60]}") ]
            rescue Transport::HttpError => error
              hint = [ 401, 403 ].include?(error.status) ? " (the token must be valid and have the event:read scope)" : ""
              [ Check.new("sentry", :fail, "#{error.message}#{hint}") ]
            rescue Toolkit::Error => error
              [ Check.new("sentry", :fail, error.message) ]
            end

            def log_checks
              window = Transport::TimeWindow.last(TRACE_LOOKBACK, now: context.now)
              events = context.backends.logs.search_logs(window: window, service: context.config.service, limit: 50)
              return [ Check.new("logs", :warn, "no events in the last hour; is the log shipper running, and does the app write events (config.rails_observe.event_destination)?") ] if events.empty?

              count = events.size == 50 ? "50+" : events.size.to_s
              [ Check.new("logs", :ok, "found #{count} events, such as #{events.map(&:event).compact.tally.max_by(&:last)&.first}") ]
            rescue Toolkit::Error => error
              [ Check.new("logs", :fail, error.message) ]
            end

            # `explain` works without a checkout, but shows no code, blame or history.
            def source_check
              return skipped("source checkout", "source_root is not set; explain will show no code or blame") unless context.config.source_root

              checkout = context.backends.source
              return Check.new("source checkout", :warn, "#{checkout.root} is not a git repository; code is shown but blame and history are not") unless checkout.repository?

              head = checkout.head
              return Check.new("source checkout", :ok, "git repository at #{head[0, 12]}") if head

              Check.new("source checkout", :warn, "#{checkout.root} has no commits yet; code is shown but blame and history are not")
            rescue UsageError => error
              Check.new("source checkout", :fail, error.message)
            end

            def config_detail
              source = context.config.path ? File.basename(context.config.path) : "environment only (no #{Config::FILENAME})"
              "#{source}#{context.config.service ? ", service #{context.config.service}" : ', no default service'}"
            end

            # Reachable and ready is ok; reachable but not ready is a warning; unreachable is a failure.
            def readiness(checks, name, configured, wait)
              unless configured
                checks << skipped(name, "not configured")
                return :unconfigured
              end

              client = yield
              ready = wait_until(wait) { client.ready? }
              checks << Check.new(name, ready ? :ok : :warn, ready ? "reachable and ready" : "reachable but not ready#{wait.positive? ? " after #{wait}s" : ''}; it may still be starting")
              ready ? :ready : :not_ready
            rescue Transport::Error => error
              checks << Check.new(name, :fail, error.message)
              :unreachable
            end

            # Tries once, then once a second until the time is up. With zero seconds it tries exactly once.
            def wait_until(seconds)
              deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
              loop do
                return true if yield
                return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

                sleep 1
              end
            end

            def span_metric_checks
              total = count("count(traces_spanmetrics_calls_total)")
              return [ Check.new("span metrics", :fail, "no traces_spanmetrics_calls_total series: is Tempo's metrics-generator on and writing to Prometheus?") ] unless total.positive?

              labelled = count('count(traces_spanmetrics_calls_total{service_version!=""})')
              [
                Check.new("span metrics", :ok, "#{total} series"),
                Check.new("release label", labelled.positive? ? :ok : :warn,
                  labelled.positive? ? "#{labelled} series carry service_version" : "no series has a service_version label; release comparison will find nothing (add service.version as a span-metrics dimension)")
              ]
            rescue Toolkit::Error => error
              [ Check.new("span metrics", :fail, error.message) ]
            end

            def count(expression)
              result = context.backends.prometheus_client.query(expression: expression).dig("data", "result")
              result.empty? ? 0 : result.first["value"].last.to_f.to_i
            end

            def trace_checks
              window = Transport::TimeWindow.last(TRACE_LOOKBACK, now: context.now)
              summary = context.backends.traces.search_traces(window: window, service: context.config.service, limit: 1).first
              return [ Check.new("traces", :warn, "no requests were traced in the last hour; send some traffic and run again") ] unless summary

              trace = context.backends.traces.get_trace(summary.id, window: window)
              [ Check.new("traces", :ok, "found #{summary.root_name} (#{summary.id[0, 8]}...)") ] + contract_checks(trace)
            rescue Toolkit::Error => error
              [ Check.new("traces", :fail, error.message) ]
            end

            def contract_checks(trace)
              root = trace.root
              [ release_check(root), contract_version_check(root), sql_check(trace) ]
            end

            def release_check(root)
              return Check.new("release tag", :ok, "service.version is #{root.release}") if root.release

              Check.new("release tag", :warn, "spans have no service.version; releases cannot be told apart (is the rails-observe gem installed?)")
            end

            def contract_version_check(root)
              version = root.resource["rails_observe.contract_version"]
              return Check.new("contract version", :warn, "not reported; the app does not run the rails-observe gem, so the toolkit's assumptions are unchecked") unless version
              return Check.new("contract version", :ok, "version #{version}") if version == SUPPORTED_CONTRACT_VERSION

              Check.new("contract version", :warn, "the app reports version #{version}; this toolkit reads version #{SUPPORTED_CONTRACT_VERSION}")
            end

            # A masked statement is unchanged by fingerprinting; one that changes still holds values or comments.
            def sql_check(trace)
              statements = trace.spans.filter_map { |span| span.attributes["db.statement"] }
              return skipped("sql masking", "the sampled trace has no SQL spans") if statements.empty?

              leaking = statements.count { |statement| Analyzers::SqlFingerprint.call(statement) != statement }
              return Check.new("sql masking", :ok, "#{statements.size} statements, none with literal values") if leaking.zero?

              Check.new("sql masking", :warn, "#{leaking} of #{statements.size} statements contain literal values or comments; upgrade the rails-observe gem (ADR 0012)")
            end

            def skipped(name, detail)
              Check.new(name, :skip, detail)
            end

            def text(checks)
              width = checks.map { |check| check.name.length }.max
              lines = checks.map { |check| "  #{SYMBOLS.fetch(check.status).ljust(4)}  #{check.name.ljust(width)}  #{check.detail}" }
              counts = %i[ok warn fail skip].map { |status| "#{checks.count { |check| check.status == status }} #{status == :fail ? 'failed' : status}" }
              [ "doctor", "", *lines, "", counts.join(", ") ].join("\n")
            end

            def json(checks)
              JSON.pretty_generate(command: NAME, checks: checks.map(&:to_h), healthy: checks.none? { |check| check.status == :fail })
            end
        end
      end
    end
  end
end
