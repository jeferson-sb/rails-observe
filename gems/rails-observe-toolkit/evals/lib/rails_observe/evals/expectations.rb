module RailsObserve
  module Evals
    # What an expectation needs to run: the adapters, the analysis window, and which release to judge against
    # which baseline.
    Context = Data.define(:metrics, :traces, :logs, :window, :service, :baseline, :release, :source, :path_prefix) do
      # source: a Toolkit::Source::Checkout of the app, or nil; path_prefix: where the app lives in the container; logs: a logs
      # adapter, or nil (the checks that need it are then inconclusive).
      def initialize(source: nil, path_prefix: "/rails", logs: nil, **rest)
        super(source: source, path_prefix: path_prefix, logs: logs, **rest)
      end
    end

    # An expectation runs one analyzer against one scenario's release and says whether it found what the
    # injected fault should produce, and nothing it should not. Every run is also checked for the things any
    # analyzer must get right: findings carry evidence, and no query literal reaches a finding. A verdict of
    # `inconclusive` is for when the data cannot support one either way, so an empty report never passes by default.
    module Expectations
      NO_DATA = /too few|No releases|Only one release|Could not compare|No traces matched/
      SQL_LITERAL = /=\s*\d/
      EMAIL = /[\w.+-]+@[\w-]+\.[\w.]+/

      class Base
        def call(context, scenario:)
          report = run_analyzer(context)
          verdict = no_data_verdict(report) || hygiene_verdict(report) || judge(report)
          Result.new(scenario: scenario, check: description, status: verdict[:status], detail: verdict[:detail], claims: report.findings.map(&:claim))
        end

        private
          def pass(detail = "ok")
            { status: :pass, detail: detail }
          end

          def fail_with(detail)
            { status: :fail, detail: detail }
          end

          # If the report says it lacked data, no verdict is possible.
          def no_data_verdict(report)
            gaps = report.limits.grep(NO_DATA)
            { status: :inconclusive, detail: gaps.join(" ") } if gaps.any?
          end

          def hygiene_verdict(report)
            return fail_with("a finding has no evidence") if report.findings.any? { |finding| finding.evidence.empty? }

            json = JSON.generate(hygiene_target(report))
            fail_with("a query literal or email reached the report") if json.match?(SQL_LITERAL) || json.match?(EMAIL)
          end

          # What is checked for leaked values. Source code lines are shown on purpose and may contain `x = 1`,
          # so reports that include code override this to leave the code out.
          def hygiene_target(report)
            report.to_h
          end

          def percent(share)
            "#{(share * 100).round}%"
          end
      end

      # The deploy comparison against the baseline must report every `expected` [kind, endpoint] pair and nothing
      # that is not `expected` or `allowed`. `allowed` is for real side effects of the fault (a crash that makes
      # failing requests slower): tolerated if reported, not required, and anything else still fails.
      class DeployComparison < Base
        def initialize(expected:, allowed: [])
          @expected = expected
          @allowed = allowed
        end

        def description
          return "deploy comparison: no changes vs baseline" if @expected.empty?

          "deploy comparison: exactly #{label(@expected)}"
        end

        private
          def run_analyzer(context)
            Toolkit::Analyzers::DeployComparison.new(metrics: context.metrics)
              .call(window: context.window, service: context.service, before: context.baseline, after: context.release)
          end

          def judge(report)
            actual = report.findings.map { |finding| [ finding.kind, finding.data[:endpoint] ] }
            missing = @expected - actual
            unexpected = actual - @expected - @allowed
            return pass if missing.empty? && unexpected.empty?

            problems = []
            problems << "missing: #{label(missing)}" if missing.any?
            problems << "unexpected: #{label(unexpected)}" if unexpected.any?
            fail_with(problems.join("; "))
          end

          def label(pairs)
            pairs.map { |kind, endpoint| "#{kind} #{endpoint}" }.join(", ")
          end
      end

      # The release's slowest requests of an endpoint must spend most of their time in a given span.
      class SelfTimeHotspot < Base
        def initialize(endpoint:, span_name:, min_share:, min_duration_ms: nil)
          @endpoint = endpoint
          @span_name = span_name
          @min_share = min_share
          @min_duration_ms = min_duration_ms
        end

        def description
          "self time: #{@endpoint} is dominated by #{@span_name}"
        end

        private
          def run_analyzer(context)
            Toolkit::Analyzers::SelfTime.new(traces: context.traces).for_endpoint(
              window: context.window, service: context.service, endpoint: @endpoint, release: context.release, min_duration_ms: @min_duration_ms, sample: 5
            )
          end

          def judge(report)
            top = report.findings.first
            return fail_with("no span took #{percent(@min_share)} of the request") unless top

            name = top.data[:span_name]
            return fail_with("the top hotspot was #{name} (#{percent(top.data[:share])}), not #{@span_name}") unless name.include?(@span_name)
            return fail_with("#{name} took #{percent(top.data[:share])}, below #{percent(@min_share)}") if top.data[:share] < @min_share

            pass("#{percent(top.data[:share])} in #{name}")
          end
      end

      # The release's requests of an endpoint must repeat each of these statements at least `min_runs` times.
      class RepeatedQuery < Base
        def initialize(endpoint:, statements:, min_runs: 20)
          @endpoint = endpoint
          @statements = statements
          @min_runs = min_runs
        end

        def description
          "repeated queries: #{@endpoint} repeats #{@statements.join(' and ')}"
        end

        private
          def run_analyzer(context)
            Toolkit::Analyzers::RepeatedQueries.new(traces: context.traces)
              .for_endpoint(window: context.window, service: context.service, endpoint: @endpoint, release: context.release, sample: 5)
          end

          def judge(report)
            missing = @statements.reject do |fragment|
              report.findings.any? { |finding| finding.data[:statement].include?(fragment) && finding.data[:runs_per_request] >= @min_runs }
            end
            missing.empty? ? pass : fail_with("not repeated at least #{@min_runs} times: #{missing.join(', ')}")
          end
      end

      # With the fault on, the explainer must find the exception, say where in the app it starts, and (given a
      # source checkout) show the failing line. It must not need to be told which file to look at.
      class ExplainsException < Base
        def initialize(endpoint:, exception_class:, path:, label:, code_includes:)
          @endpoint = endpoint
          @exception_class = exception_class
          @path = path
          @label = label
          @code_includes = code_includes
        end

        def description
          "explain: #{@endpoint} fails with #{@exception_class} in #{@label}, with the failing code"
        end

        private
          def run_analyzer(context)
            Toolkit::Analyzers::ExplainExceptions.new(traces: context.traces, source: context.source, path_prefix: context.path_prefix)
              .for_endpoint(window: context.window, service: context.service, endpoint: @endpoint, release: context.release, sample: 10)
          end

          def hygiene_target(report)
            hash = report.to_h
            hash[:findings].each { |finding| finding[:data] = finding[:data].except(:code, :recent_changes, :blame) }
            hash
          end

          def judge(report)
            top = report.findings.first
            return fail_with("no exception was explained") unless top

            data = top.data
            return fail_with("explained #{data[:exception_class]}, not #{@exception_class}") unless data[:exception_class] == @exception_class
            return fail_with("located it at #{data.dig(:top_frame, :path)}, not #{@path}") unless data.dig(:top_frame, :path) == @path
            return fail_with("located it in #{data.dig(:top_frame, :label)}, not #{@label}") unless data.dig(:top_frame, :label).to_s.include?(@label)

            failing_line = data.dig(:code, :lines)&.find { |line| line[:highlight] }
            return fail_with("no source code was shown for the failing line") unless failing_line
            return fail_with("the failing line shown was #{failing_line[:text].strip.inspect}") unless failing_line[:text].include?(@code_includes)

            pass("#{data[:requests_affected]} of #{data[:requests_examined]} failed requests, #{data[:top_frame][:path]}:#{data[:top_frame][:line]}")
          end
      end

      # Without a logs backend there is nothing to check, which is not a pass.
      module NeedsLogs
        def call(context, scenario:)
          return super if context.logs

          Result.new(scenario: scenario, check: description, status: :inconclusive, detail: "no logs backend is configured (set LOKI_URL)", claims: [])
        end
      end

      # The same crash as ExplainsException, explained from the app's `exception.reported` events in the logs instead of from
      # failed requests in the traces: the same analyzer, a different family of backend (ADR 0019).
      class ExplainsExceptionFromLogs < ExplainsException
        prepend NeedsLogs

        def initialize(**options)
          super(endpoint: nil, **options)
        end

        def description
          "explain (logs): #{@exception_class} in #{@label}, with the failing code"
        end

        private
          def run_analyzer(context)
            Toolkit::Analyzers::ExplainExceptions.new(logs: context.logs, source: context.source, path_prefix: context.path_prefix)
              .for_logs(window: context.window, service: context.service, release: context.release, sample: 100)
          end
      end

      # A healthy release reports no exceptions.
      class NoExceptionEvents < Base
        prepend NeedsLogs

        def description
          "explain (logs): no exceptions reported"
        end

        private
          def no_data_verdict(_report)
            nil
          end

          def run_analyzer(context)
            Toolkit::Analyzers::ExplainExceptions.new(logs: context.logs, source: context.source, path_prefix: context.path_prefix)
              .for_logs(window: context.window, service: context.service, release: context.release, sample: 100)
          end

          def judge(report)
            report.findings.empty? ? pass : fail_with("#{report.findings.size} exception(s) were reported by a healthy release")
          end
      end

      # A healthy release has no failed requests to explain: finding none is the right answer, not a lack of data.
      class NoExceptions < Base
        def initialize(endpoint:)
          @endpoint = endpoint
        end

        def description
          "explain: no failed requests on #{@endpoint}"
        end

        private
          def no_data_verdict(_report)
            nil
          end

          def run_analyzer(context)
            Toolkit::Analyzers::ExplainExceptions.new(traces: context.traces, source: context.source, path_prefix: context.path_prefix)
              .for_endpoint(window: context.window, service: context.service, endpoint: @endpoint, release: context.release, sample: 10)
          end

          def judge(report)
            report.findings.empty? ? pass : fail_with("explained #{report.findings.size} exception(s) on a healthy release")
          end
      end

      # A healthy release must not look like it has a query in a loop.
      class NoRepeatedQueries < Base
        def initialize(endpoint:)
          @endpoint = endpoint
        end

        def description
          "repeated queries: none on #{@endpoint}"
        end

        private
          def run_analyzer(context)
            Toolkit::Analyzers::RepeatedQueries.new(traces: context.traces)
              .for_endpoint(window: context.window, service: context.service, endpoint: @endpoint, release: context.release, sample: 5)
          end

          def judge(report)
            report.findings.empty? ? pass : fail_with("reported #{report.findings.size} repeated statement(s) on a healthy release")
          end
      end
    end
  end
end
