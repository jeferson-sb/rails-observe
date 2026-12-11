require "time"

module Rails
  module Observe
    module Events
      # Writes every Rails.event event as one JSON line. Each line carries the service, release and
      # environment, and when an OpenTelemetry span is active its trace_id/span_id, so logs can be
      # joined to traces and to the version that produced them.
      class JsonSubscriber
        def initialize(io, config)
          @io = io
          @config = config
        end

        def emit(event)
          @io.write("#{ActiveSupport::JSON.encode(serialize(event))}\n")
        end

        private
          # Everything that leaves through events goes through this one redactor, whatever emitted the event.
          def redactor
            @config.redactor
          end

          def serialize(event)
            {
              timestamp: Time.at(0, event[:timestamp], :nsec).utc.iso8601(6),
              name: event[:name],
              service: @config.service_name,
              release: @config.release,
              environment: @config.environment,
              **trace_fields,
              payload: redactor.value(serialize_payload(event[:payload])),
              tags: redactor.value(event[:tags]),
              context: redactor.value(event[:context]),
              source: app_source(event[:source_location])
            }.compact
          end

          # Event objects (Rails.event.notify(SomeEvent.new)) are serialized by the subscriber.
          def serialize_payload(payload)
            payload.respond_to?(:serialize) ? payload.serialize : payload
          end

          def trace_fields
            return {} unless defined?(OpenTelemetry::Trace)

            span_context = OpenTelemetry::Trace.current_span.context
            return {} unless span_context.valid?

            { trace_id: span_context.hex_trace_id, span_id: span_context.hex_span_id }
          end

          # Only events emitted from app code get a source; for Rails' own events it would
          # point into the framework and just add noise.
          def app_source(location)
            root = "#{@config.source_root}/"
            return unless location && location[:filepath].to_s.start_with?(root)

            "#{location[:filepath].delete_prefix(root)}:#{location[:lineno]}"
          end
      end
    end
  end
end
