module RailsObserve
  module Toolkit
    # A whole trace. `id` is always 32 lowercase hex characters, whatever form the backend used.
    # `raw` is the backend's own payload; `url` links to it in the backend's UI when one is configured.
    Trace = Data.define(:id, :spans, :url, :raw) do
      # The request span: the one without a parent, or, if the root was not captured, the earliest span.
      def root
        spans.find(&:root?) || spans.min_by(&:start_time)
      end

      def duration_ms
        ((spans.map(&:end_time).max - spans.map(&:start_time).min) * 1000).round(3)
      end

      def children_of(span)
        spans.select { |candidate| candidate.parent_id == span.id }
      end

      def error_spans
        spans.select(&:error?)
      end
    end

    # What a search returns for one trace, before the whole trace is fetched.
    TraceSummary = Data.define(:id, :root_service, :root_name, :start_time, :duration_ms, :matched_spans, :query, :url, :raw)
  end
end
