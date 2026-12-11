module RailsObserve
  module Toolkit
    module Analyzers
      # Finds traces matching some filters and fetches them whole, for the analyzers that look inside traces.
      # It costs one search plus one fetch per trace, all against the call budget.
      class TraceSample
        include Support

        Sample = Data.define(:traces, :evidence, :limits)

        def initialize(traces:)
          @traces = traces
          require_capability!(traces, :traces)
        end

        def fetch(window:, sample: 5, **filters)
          summaries = @traces.search_traces(window: window, limit: sample, **filters)
          traces, missing = fetch_all(summaries, window)

          Sample.new(traces: traces, evidence: evidence(summaries, traces, window, filters), limits: limits(summaries, missing, sample))
        end

        private
          # A trace can age out of the backend between the search and the fetch.
          def fetch_all(summaries, window)
            missing = 0
            traces = summaries.filter_map do |summary|
              @traces.get_trace(summary.id, window: window)
            rescue Transport::NotFound
              missing += 1
              nil
            end
            [ traces, missing ]
          end

          def evidence(summaries, traces, window, filters)
            search = evidence_for(@traces, "search_traces", window, filters, query: summaries.first&.query)
            [ search ] + traces.map { |trace| evidence_for(@traces, "get_trace", window, { trace_id: trace.id }, query: nil, url: trace.url) }
          end

          def limits(summaries, missing, sample)
            notes = []
            notes << "No traces matched, so nothing could be examined." if summaries.empty?
            notes << "#{missing} matching trace(s) could not be fetched; they may have aged out." if missing.positive?
            notes << "Only #{summaries.size} of the #{sample} requested traces matched; the result rests on few samples." if summaries.any? && summaries.size < sample
            notes
          end
      end
    end
  end
end
