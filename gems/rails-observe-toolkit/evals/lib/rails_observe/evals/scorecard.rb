module RailsObserve
  module Evals
    # The outcome of a run: a table people can read, a JSON file tools can read, and an exit code CI can act on.
    class Scorecard
      EXIT_PASS = 0
      EXIT_FAIL = 1
      EXIT_INCONCLUSIVE = 2

      SYMBOLS = { pass: "PASS", fail: "FAIL", inconclusive: "????" }.freeze

      attr_reader :results

      def initialize(results)
        @results = results
      end

      def exit_code
        return EXIT_FAIL if results.any?(&:fail?)
        return EXIT_INCONCLUSIVE if results.empty? || results.any?(&:inconclusive?)

        EXIT_PASS
      end

      def summary
        counts = %i[pass fail inconclusive].to_h { |status| [ status, results.count { |result| result.status == status } ] }
        "#{counts[:pass]}/#{results.size} passed, #{counts[:fail]} failed, #{counts[:inconclusive]} inconclusive"
      end

      def to_s
        width = results.map { |result| result.scenario.length }.max.to_i
        lines = results.map { |result| "#{SYMBOLS.fetch(result.status)}  #{result.scenario.ljust(width)}  #{result.check}" }
        problems = results.reject(&:pass?).map { |result| "  #{result.scenario}: #{result.check}\n    #{result.status}: #{result.detail}\n#{claims(result)}" }

        [ *lines, "", summary, *(problems.any? ? [ "", "Details:", *problems ] : []) ].join("\n")
      end

      def to_h
        { summary: summary, exit_code: exit_code, results: results.map(&:to_h) }
      end

      private
        def claims(result)
          result.claims.map { |claim| "    - #{claim}" }.join("\n")
        end
    end
  end
end
