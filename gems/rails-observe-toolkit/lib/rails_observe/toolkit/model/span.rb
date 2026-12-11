module RailsObserve
  module Toolkit
    SpanEvent = Data.define(:name, :time, :attributes)

    # One span of a trace, normalized from the backend's format. Attribute names follow OpenTelemetry
    # semantic conventions; `resource` holds the attributes of the emitting service (service.name,
    # service.version, ...).
    Span = Data.define(:id, :parent_id, :name, :kind, :start_time, :duration_ms, :status, :attributes, :resource, :events) do
      def service
        resource["service.name"]
      end

      def release
        resource["service.version"]
      end

      def error?
        status == :error
      end

      def end_time
        start_time + (duration_ms / 1000.0)
      end

      def root?
        parent_id.nil?
      end
    end
  end
end
