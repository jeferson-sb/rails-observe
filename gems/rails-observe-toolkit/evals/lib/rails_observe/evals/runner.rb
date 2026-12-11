module RailsObserve
  module Evals
    # Scores every scenario in a manifest against the catalog. A backend that cannot be reached is not an
    # analyzer failure, so transport errors make that check inconclusive instead of failing it.
    class Runner
      # source: a Toolkit::Source::Checkout of the example app, for the checks that read code (or nil).
      def initialize(manifest:, metrics:, traces:, logs: nil, source: nil, path_prefix: "/rails", now: Time.now)
        @manifest = manifest
        @metrics = metrics
        @traces = traces
        @logs = logs
        @source = source
        @path_prefix = path_prefix
        @window = manifest.window(now: now)
      end

      def call
        @manifest.candidates.flat_map { |run| results_for(run) }
      end

      private
        def results_for(run)
          expectations = Catalog.expectations_for(run.name)
          return [ no_expectations(run) ] unless expectations

          context = Context.new(
            metrics: @metrics, traces: @traces, logs: @logs, window: @window, service: @manifest.service, baseline: @manifest.baseline_run.release,
            release: run.release, source: @source, path_prefix: @path_prefix
          )
          expectations.map { |expectation| run_one(expectation, context, run.name) }
        end

        def run_one(expectation, context, scenario)
          expectation.call(context, scenario: scenario)
        rescue Toolkit::Transport::Error => error
          Result.new(scenario: scenario, check: expectation.description, status: :inconclusive, detail: "backend error: #{error.message}", claims: [])
        end

        def no_expectations(run)
          Result.new(scenario: run.name, check: "scenario has expectations", status: :inconclusive, detail: "the catalog has no expectations for #{run.name.inspect}", claims: [])
        end
    end
  end
end
