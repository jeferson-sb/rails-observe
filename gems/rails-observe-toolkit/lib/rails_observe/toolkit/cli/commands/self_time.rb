module RailsObserve
  module Toolkit
    module Cli
      module Commands
        class SelfTime < Base
          NAME = "self-time".freeze
          USAGE = "self-time ENDPOINT [options]".freeze
          SUMMARY = "Show where an endpoint's time goes: sample matching traces and attribute time to the spans that spend it themselves.".freeze

          private
            def add_options(parser, options)
              parser.on("--release NAME", "only requests served by this release") { |value| options[:release] = value }
              parser.on("--min-duration-ms N", Float, "only requests at least this slow (use this to look at the slow ones)") { |value| options[:min_duration_ms] = value }
              parser.on("--sample N", Integer, "traces to fetch (default 5)") { |value| options[:sample] = value }
              parser.on("--min-share F", Float, "smallest share of the request worth reporting, 0 to 1 (default 0.1)") { |value| options[:min_share] = value }
              parser.on("--limit N", Integer, "most hotspots to list (default 3)") { |value| options[:limit] = value }
            end

            def execute(options, arguments)
              report = Analyzers::SelfTime.new(traces: context.backends.traces).for_endpoint(
                window: analysis_window(options), endpoint: endpoint_argument(arguments), service: service_for(options), release: options[:release],
                min_duration_ms: options[:min_duration_ms], sample: options.fetch(:sample, 5),
                min_share: options.fetch(:min_share, 0.1), limit: options.fetch(:limit, 3)
              )
              emit_report(report, options)
            end
        end
      end
    end
  end
end
