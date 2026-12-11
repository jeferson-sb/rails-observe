module RailsObserve
  module Toolkit
    module Cli
      module Commands
        class Explain < Base
          NAME = "explain".freeze
          USAGE = "explain [options]".freeze
          SUMMARY = "Explain failing requests: group their exceptions, show the failing code, who last changed it and the file's history.".freeze

          private
            def add_options(parser, options)
              parser.on("--trace ID", "explain this one trace instead of searching for failed requests") { |value| options[:trace] = value }
              parser.on("--endpoint NAME", "only failed requests of this endpoint, for example \"POST /orders\"") { |value| options[:endpoint] = value }
              parser.on("--release NAME", "only requests served by this release") { |value| options[:release] = value }
              parser.on("--sample N", Integer, "failed requests to fetch (default 10)") { |value| options[:sample] = value }
              parser.on("--limit N", Integer, "most distinct exceptions to list (default 5)") { |value| options[:limit] = value }
            end

            def execute(options, _arguments)
              explainer = Analyzers::ExplainExceptions.new(traces: context.backends.traces, source: context.backends.source, path_prefix: context.config.source_path_prefix)
              report = options[:trace] ? explain_trace(explainer, options) : explain_failures(explainer, options)
              emit_report(report, options)
            end

            def explain_trace(explainer, options)
              explainer.for_trace(context.backends.traces.get_trace(options[:trace]))
            end

            def explain_failures(explainer, options)
              explainer.for_endpoint(
                window: analysis_window(options), service: service_for(options), endpoint: options[:endpoint], release: options[:release],
                sample: options.fetch(:sample, 10), limit: options.fetch(:limit, 5)
              )
            end
        end
      end
    end
  end
end
