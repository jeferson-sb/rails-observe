module RailsObserve
  module Toolkit
    module Adapters
      # The `traces` capability, backed by Grafana Tempo.
      class Tempo < Base
        CAPABILITIES = %i[traces].freeze

        # url_template: a link to a trace in your UI, with `{trace_id}` where the id goes, for example
        # "http://localhost:3001/explore?...{trace_id}...". Left out, traces carry no url.
        def initialize(client, url_template: nil)
          @client = client
          @url_template = url_template
        end

        # Requests (server spans) matching the filters, newest first as Tempo orders them.
        def search_traces(window:, service: nil, endpoint: nil, release: nil, min_duration_ms: nil, errors_only: false, limit: 20)
          query = TraceQL.request_spans(service: service, endpoint: endpoint, release: release, min_duration_ms: min_duration_ms, errors_only: errors_only)
          result = @client.search(query: query, window: window, limit: limit)

          Array(result["traces"]).map { |raw| summary(raw, query) }
        end

        def get_trace(id, window: nil)
          OtlpTraceParser.parse(@client.trace(id, window: window), url_template: @url_template)
        end

        private
          def summary(raw, query)
            id = Ids.trace_from_hex(raw["traceID"])
            TraceSummary.new(
              id: id,
              root_service: raw["rootServiceName"],
              root_name: raw["rootTraceName"],
              start_time: Time.at(0, Integer(raw["startTimeUnixNano"] || 0), :nsec),
              duration_ms: raw["durationMs"],
              matched_spans: raw.dig("spanSet", "matched") || 0,
              query: query,
              url: @url_template&.gsub("{trace_id}", id),
              raw: raw
            )
          end
      end
    end
  end
end
