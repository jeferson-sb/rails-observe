module RailsObserve
  module Toolkit
    module Analyzers
      # Finds SQL statements that run many times within one request. Rails sends bind values separately, so the
      # same statement text repeated per request is the signature of a query inside a loop (an N+1).
      class RepeatedQueries
        include Support

        NAME = "repeated_queries".freeze
        HINT = "The same statement running many times in one request is typical of a query inside a loop (an N+1).".freeze
        STATEMENT_IN_CLAIM = 110

        def initialize(traces:)
          @sampler = TraceSample.new(traces: traces)
          @traces = traces
        end

        def for_trace(trace, threshold: 5)
          root = trace.root
          window = Transport::TimeWindow.new(from: root.start_time, to: [ root.end_time, root.start_time + 0.001 ].max)
          analyze([ trace ], evidence: [ evidence_for(@traces, "get_trace", window, { trace_id: trace.id }, query: nil, url: trace.url) ], notes: [], threshold: threshold)
        end

        def for_endpoint(window:, endpoint:, service: nil, release: nil, min_duration_ms: nil, sample: 5, threshold: 5)
          fetched = @sampler.fetch(window: window, sample: sample, service: service, endpoint: endpoint, release: release, min_duration_ms: min_duration_ms)
          analyze(fetched.traces, evidence: fetched.evidence, notes: fetched.limits, threshold: threshold)
        end

        private
          def analyze(traces, evidence:, notes:, threshold:)
            return Report.new(analyzer: NAME, findings: [], limits: notes) if traces.empty?

            per_statement = traces.flat_map { |trace| statements_in(trace) }.group_by(&:first).transform_values { |rows| rows.map(&:last) }
            repeated = per_statement.filter_map { |statement, rows| summarize(statement, rows, traces.size) }
            repeated = repeated.select { |entry| entry[:median_count] >= threshold }.sort_by { |entry| -entry[:median_total_ms] }

            Report.new(analyzer: NAME, findings: repeated.map { |entry| finding(entry, traces, evidence) }, limits: notes)
          end

          # [fingerprint, { count:, total_ms: }] for each distinct query shape in one trace. Statements are
          # grouped by shape, not text: a loop runs one query with a different value each time.
          def statements_in(trace)
            with_sql = trace.spans.select { |span| span.attributes["db.statement"] }
            with_sql.group_by { |span| SqlFingerprint.call(span.attributes["db.statement"]) }.map do |statement, spans|
              [ statement, { count: spans.size, total_ms: spans.sum(&:duration_ms) } ]
            end
          end

          # A statement missing from a trace ran zero times there, which matters for the median.
          def summarize(statement, rows, trace_count)
            counts = rows.map { |row| row[:count] } + Array.new(trace_count - rows.size, 0)
            totals = rows.map { |row| row[:total_ms] } + Array.new(trace_count - rows.size, 0.0)
            { statement: statement, median_count: Stats.median(counts), max_count: counts.max, median_total_ms: Stats.median(totals) }
          end

          def finding(entry, traces, evidence)
            shown = entry[:statement].length > STATEMENT_IN_CLAIM ? "#{entry[:statement][0, STATEMENT_IN_CLAIM]}..." : entry[:statement]
            scope = traces.one? ? "In trace #{traces.first.id}" : "Across #{traces.size} traces of #{traces.first.root.name}"
            claim = "#{scope}, `#{shown}` ran #{format('%g', entry[:median_count])} times per request, taking #{format_ms(entry[:median_total_ms])} in total."

            Finding.new(
              analyzer: NAME, kind: :repeated_query, claim: claim,
              data: { statement: entry[:statement], runs_per_request: entry[:median_count], max_runs: entry[:max_count], total_ms_per_request: entry[:median_total_ms].round(1),
                      traces_examined: traces.size, trace_ids: traces.map(&:id), hint: HINT },
              evidence: evidence
            )
          end
      end
    end
  end
end
