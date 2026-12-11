module RailsObserve
  module Toolkit
    module Cli
      module Commands
        class RepeatedQueries < Base
          NAME = "repeated-queries".freeze
          USAGE = "repeated-queries ENDPOINT [options]".freeze
          SUMMARY = "Find SQL statements that run many times within one request (typical of an N+1 query).".freeze

          private
            def add_options(parser, options)
              parser.on("--release NAME", "only requests served by this release") { |value| options[:release] = value }
              parser.on("--min-duration-ms N", Float, "only requests at least this slow") { |value| options[:min_duration_ms] = value }
              parser.on("--sample N", Integer, "traces to fetch (default 5)") { |value| options[:sample] = value }
              parser.on("--threshold N", Integer, "runs per request that count as repeated (default 5)") { |value| options[:threshold] = value }
            end

            def execute(options, arguments)
              report = Analyzers::RepeatedQueries.new(traces: context.backends.traces).for_endpoint(
                window: analysis_window(options), endpoint: endpoint_argument(arguments), service: service_for(options), release: options[:release],
                min_duration_ms: options[:min_duration_ms], sample: options.fetch(:sample, 5), threshold: options.fetch(:threshold, 5)
              )
              emit_report(report, options)
            end
        end
      end
    end
  end
end
