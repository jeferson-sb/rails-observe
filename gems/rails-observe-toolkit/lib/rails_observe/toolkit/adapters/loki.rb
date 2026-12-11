module RailsObserve
  module Toolkit
    module Adapters
      # The `logs` capability, backed by Grafana Loki, holding the in-app gem's JSON events (see its CONTRACT.md). The shipper turns
      # service, release, environment and the event name into labels; everything else stays in the line and is parsed here.
      class Loki < Base
        CAPABILITIES = %i[logs].freeze
        MAX_BODY = 2_000
        SERVER_ERROR = 500

        def initialize(client)
          @client = client
        end

        # Events matching the filters, newest first. `event` is an event name such as "exception.reported"; `contains` is text
        # that must appear in the line; `trace_id` finds the events of one request.
        def search_logs(window:, service:, release: nil, event: nil, trace_id: nil, contains: nil, limit: 100)
          query = LogQL.events(service: service, release: release, event: event, trace_id: trace_id, contains: contains)
          result = @client.query_range(query: query, window: window, limit: limit)

          events = Array(result.dig("data", "result")).flat_map { |stream| stream_events(stream, query) }
          events.sort_by(&:time).reverse.first(limit)
        end

        private
          def stream_events(stream, query)
            labels = stream["stream"] || {}
            Array(stream["values"]).map { |nanoseconds, line| log_event(labels, nanoseconds, line, query) }
          end

          def log_event(labels, nanoseconds, line, query)
            parsed = parse(line)
            attributes = parsed["payload"].is_a?(Hash) ? parsed["payload"] : {}
            event = parsed["name"] || labels["event"]
            LogEvent.new(
              time: Time.at(0, Integer(nanoseconds), :nsec).utc, service: parsed["service"] || labels["service"], release: parsed["release"] || labels["release"],
              event: event, severity: severity(event, attributes), trace_id: parsed["trace_id"], span_id: parsed["span_id"],
              body: line.to_s[0, MAX_BODY], attributes: attributes, query: query, url: nil, raw: { labels: labels, line: line.to_s[0, MAX_BODY] }
            )
          end

          def parse(line)
            parsed = JSON.parse(line)
            parsed.is_a?(Hash) ? parsed : {}
          rescue JSON::ParserError, TypeError
            {}
          end

          def severity(event, attributes)
            return "error" if event == "exception.reported"
            return "error" if event == "action_controller.request_completed" && attributes["status"].to_i >= SERVER_ERROR

            "info"
          end
      end
    end
  end
end
