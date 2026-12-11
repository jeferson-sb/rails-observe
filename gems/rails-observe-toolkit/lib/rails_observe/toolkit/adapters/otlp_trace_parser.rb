module RailsObserve
  module Toolkit
    module Adapters
      # Trace and span ids in one canonical form: lowercase hex, 32 characters for a trace and 16 for a
      # span. Tempo is inconsistent about them: search results use hex with leading zeros dropped, while
      # trace payloads use base64, so the same trace has two spellings until both are normalized.
      module Ids
        def self.trace_from_hex(value)
          value.to_s.downcase.rjust(32, "0")
        end

        def self.span_from_hex(value)
          value.to_s.downcase.rjust(16, "0")
        end

        def self.from_base64(value, width:)
          value.to_s.unpack1("m0").unpack1("H*").rjust(width, "0")
        rescue ArgumentError
          raise Transport::InvalidResponse, "expected a base64 id, got #{value.inspect}"
        end
      end

      # Turns Tempo's OTLP JSON for one trace into a Trace. Every list is optional in that format
      # (OTLP omits empty ones), so a missing `attributes`, `events` or `status` is normal.
      module OtlpTraceParser
        KINDS = {
          "SPAN_KIND_SERVER" => :server, "SPAN_KIND_CLIENT" => :client, "SPAN_KIND_INTERNAL" => :internal,
          "SPAN_KIND_PRODUCER" => :producer, "SPAN_KIND_CONSUMER" => :consumer
        }.freeze
        STATUSES = { "STATUS_CODE_ERROR" => :error, "STATUS_CODE_OK" => :ok }.freeze

        def self.parse(raw, url_template: nil)
          batches = raw["batches"] || raw["resourceSpans"] or raise Transport::InvalidResponse, "the payload has no spans"
          raw_spans = batches.flat_map { |batch| spans_of(batch) }
          raise Transport::InvalidResponse, "the trace has no spans" if raw_spans.empty?

          trace_id = Ids.from_base64(raw_spans.first[:span]["traceId"], width: 32)
          spans = raw_spans.map { |entry| span(entry[:span], entry[:resource]) }
          Trace.new(id: trace_id, spans: spans, url: url_template&.gsub("{trace_id}", trace_id), raw: raw)
        end

        def self.spans_of(batch)
          resource = attributes(batch.dig("resource", "attributes"))
          scopes = batch["scopeSpans"] || batch["instrumentationLibrarySpans"] || []
          scopes.flat_map { |scope| (scope["spans"] || []).map { |span| { span: span, resource: resource } } }
        end
        private_class_method :spans_of

        def self.span(raw, resource)
          started = nanos(raw["startTimeUnixNano"])
          finished = nanos(raw["endTimeUnixNano"])
          parent = raw["parentSpanId"].to_s

          Span.new(
            id: Ids.from_base64(raw["spanId"], width: 16),
            parent_id: parent.empty? ? nil : Ids.from_base64(parent, width: 16),
            name: raw["name"],
            kind: KINDS.fetch(raw["kind"], :internal),
            start_time: Time.at(0, started, :nsec),
            duration_ms: ((finished - started) / 1_000_000.0).round(3),
            status: STATUSES.fetch(raw.dig("status", "code"), :unset),
            attributes: attributes(raw["attributes"]),
            resource: resource,
            events: (raw["events"] || []).map { |event| span_event(event) }
          )
        end
        private_class_method :span

        def self.span_event(raw)
          SpanEvent.new(name: raw["name"], time: Time.at(0, nanos(raw["timeUnixNano"]), :nsec), attributes: attributes(raw["attributes"]))
        end
        private_class_method :span_event

        def self.attributes(list)
          (list || []).to_h { |entry| [ entry["key"], value(entry["value"]) ] }
        end

        # OTLP wraps every value in a one-key object naming its type; 64-bit integers arrive as strings.
        def self.value(wrapped)
          type, raw = (wrapped || {}).first
          case type
          when "stringValue", "boolValue", "bytesValue" then raw
          when "intValue" then Integer(raw)
          when "doubleValue" then Float(raw)
          when "arrayValue" then (raw["values"] || []).map { |item| value(item) }
          when "kvlistValue" then attributes(raw["values"])
          end
        end

        def self.nanos(value)
          Integer(value || 0)
        end
        private_class_method :nanos
      end
    end
  end
end
