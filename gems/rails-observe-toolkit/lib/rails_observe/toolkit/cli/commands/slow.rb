module RailsObserve
  module Toolkit
    module Cli
      module Commands
        class Slow < Base
          NAME = "slow".freeze
          USAGE = "slow [options]".freeze
          SUMMARY = "Rank endpoints by how slow they typically are (median of the per-step p95), with throughput and error rate.".freeze

          private
            def add_options(parser, options)
              parser.on("--release NAME", "only requests served by this release") { |value| options[:release] = value }
              parser.on("--limit N", Integer, "how many endpoints to list (default 5)") { |value| options[:limit] = value }
              parser.on("--percentile P", Float, "latency percentile, between 0 and 1 (default 0.95)") { |value| options[:percentile] = value }
            end

            def execute(options, _arguments)
              report = Analyzers::SlowestEndpoints.new(metrics: context.backends.metrics).call(
                window: analysis_window(options), service: service_for(options), release: options[:release],
                limit: options.fetch(:limit, 5), percentile: options.fetch(:percentile, 0.95)
              )
              emit_report(report, options)
            end
        end
      end
    end
  end
end
