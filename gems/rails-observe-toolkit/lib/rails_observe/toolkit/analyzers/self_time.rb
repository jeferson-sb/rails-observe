module RailsObserve
  module Toolkit
    module Analyzers
      # Where a request's time actually goes. A span's self time is its duration minus the time covered by its
      # children, so a slow parent is attributed to what it does itself, not to the work it waits on. Spans with
      # the same name are added together (all `SELECT products` spans, say), across every trace examined.
      class SelfTime
        include Support

        NAME = "self_time".freeze
        STANDING_LIMIT = "Self time is a span's duration minus the time covered by its children; work not wrapped in a span is attributed to its parent.".freeze
        GroupTotals = Data.define(:name, :kind, :calls, :self_ms, :sample_statement)

        def initialize(traces:)
          @sampler = TraceSample.new(traces: traces)
          @traces = traces
        end

        def for_trace(trace, min_share: 0.1, limit: 3)
          root = trace.root
          window = Transport::TimeWindow.new(from: root.start_time, to: [ root.end_time, root.start_time + 0.001 ].max)
          analyze([ trace ], evidence: [ evidence_for(@traces, "get_trace", window, { trace_id: trace.id }, query: nil, url: trace.url) ], notes: [], min_share: min_share, limit: limit)
        end

        def for_endpoint(window:, endpoint:, service: nil, release: nil, min_duration_ms: nil, sample: 5, min_share: 0.1, limit: 3)
          fetched = @sampler.fetch(window: window, sample: sample, service: service, endpoint: endpoint, release: release, min_duration_ms: min_duration_ms)
          analyze(fetched.traces, evidence: fetched.evidence, notes: fetched.limits, min_share: min_share, limit: limit)
        end

        # Self time of one span in milliseconds.
        def self.self_time_ms(trace, span)
          covered = union_length(trace.children_of(span).filter_map { |child| clip(child, span) })
          [ span.duration_ms - (covered * 1000), 0 ].max
        end

        def self.clip(child, parent)
          from = [ child.start_time, parent.start_time ].max
          to = [ child.end_time, parent.end_time ].min
          [ from, to ] if to > from
        end

        # Total length in seconds covered by possibly overlapping [from, to] intervals.
        def self.union_length(intervals)
          merged = intervals.sort_by(&:first).each_with_object([]) do |(from, to), result|
            if result.any? && from <= result.last[1]
              result.last[1] = [ result.last[1], to ].max
            else
              result << [ from, to ]
            end
          end
          merged.sum { |from, to| to - from }
        end

        private
          def analyze(traces, evidence:, notes:, min_share:, limit:)
            return Report.new(analyzer: NAME, findings: [], limits: notes) if traces.empty?

            total_request_ms = traces.sum { |trace| trace.root.duration_ms }
            return Report.new(analyzer: NAME, findings: [], limits: notes + [ "The requests have no measurable duration." ]) unless total_request_ms.positive?

            groups = totals(traces).values.sort_by { |group| -group.self_ms }
            hotspots = groups.select { |group| group.self_ms / total_request_ms >= min_share }.first(limit)

            findings = hotspots.map { |group| finding(group, traces, total_request_ms, evidence) }
            Report.new(analyzer: NAME, findings: findings, limits: notes + [ STANDING_LIMIT ])
          end

          def totals(traces)
            traces.each_with_object({}) do |trace, totals|
              trace.spans.each do |span|
                previous = totals[span.name]
                totals[span.name] = GroupTotals.new(
                  name: span.name, kind: span.kind, calls: (previous&.calls || 0) + 1,
                  self_ms: (previous&.self_ms || 0) + self.class.self_time_ms(trace, span),
                  sample_statement: previous&.sample_statement || fingerprint_of(span)
                )
              end
            end
          end

          # The shape of the span's SQL, never its literal values.
          def fingerprint_of(span)
            statement = span.attributes["db.statement"]
            SqlFingerprint.call(statement) if statement
          end

          def finding(group, traces, total_request_ms, evidence)
            share = group.self_ms / total_request_ms
            per_request = group.self_ms / traces.size
            scope = traces.one? ? "In trace #{traces.first.id} (#{traces.first.root.name}, #{format_ms(traces.first.root.duration_ms)})" : "Across #{traces.size} traces of #{traces.first.root.name} (#{format_ms(total_request_ms / traces.size)} each on average)"
            calls = group.calls / traces.size.to_f
            claim = "#{scope}, #{format_percent(share)} of the time (#{format_ms(per_request)} per request) is spent in #{group.name} itself, in #{format('%g', calls.round(1))} call(s) per request, not in anything it calls."

            Finding.new(
              analyzer: NAME, kind: :self_time_hotspot, claim: claim,
              data: { span_name: group.name, span_kind: group.kind, share: share.round(4), self_ms_per_request: per_request.round(1), calls_per_request: calls.round(2),
                      traces_examined: traces.size, trace_ids: traces.map(&:id), sample_statement: group.sample_statement }.compact,
              evidence: evidence
            )
          end
      end
    end
  end
end
