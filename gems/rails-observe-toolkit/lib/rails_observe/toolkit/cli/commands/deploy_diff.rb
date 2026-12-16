module RailsObserve
  module Toolkit
    module Cli
      module Commands
        class DeployDiff < Base
          NAME = "deploy-diff".freeze
          USAGE = "deploy-diff [options]".freeze
          SUMMARY = "Compare each endpoint's latency and error rate between two releases (the two newest by default).".freeze

          private
            def add_options(parser, options)
              parser.on("--endpoint NAME", "only this endpoint, for example \"POST /orders\"") { |value| options[:endpoint] = value }
              parser.on("--before RELEASE", "the older release") { |value| options[:before] = value }
              parser.on("--after RELEASE", "the newer release") { |value| options[:after] = value }
              parser.on("--min-ratio F", Float, "smallest latency ratio to report (default 2.0)") { |value| options[:min_ratio] = value }
              parser.on("--min-delta-ms F", Float, "smallest latency change in ms to report (default 20)") { |value| options[:min_delta_ms] = value }
              parser.on("--min-error-delta F", Float, "smallest error rate change to report, 0 to 1 (default 0.02)") { |value| options[:min_error_delta] = value }
              parser.on("--min-points N", Integer, "samples needed per release (default 3)") { |value| options[:min_points] = value }
              parser.on("--min-requests-per-step N", Integer, "requests an endpoint needs per step in each release to be compared (default 10)") { |value| options[:min_requests_per_step] = value }
            end

            def execute(options, _arguments)
              thresholds = options.slice(:min_ratio, :min_delta_ms, :min_error_delta, :min_points, :min_requests_per_step)
              report = Analyzers::DeployComparison.new(metrics: context.backends.metrics).call(
                window: analysis_window(options), service: service_for(options), endpoint: options[:endpoint],
                before: options[:before], after: options[:after], **thresholds
              )
              emit_report(report, options)
            end
        end
      end
    end
  end
end
