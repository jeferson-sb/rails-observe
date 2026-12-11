module Rails
  module Observe
    # Wraps a span exporter so that every span is redacted just before it leaves the process: its attributes
    # (URL, headers, user ids, SQL) and its events, which include the exception message and stack trace that
    # OpenTelemetry's instrumentation records on its own. The spans handed to other processors are left untouched.
    class RedactingExporter
      def initialize(exporter, redactor)
        @exporter = exporter
        @redactor = redactor
      end

      def export(span_datas, timeout: nil)
        @exporter.export(span_datas.map { |data| redact(data) }, timeout: timeout)
      end

      def force_flush(timeout: nil)
        @exporter.force_flush(timeout: timeout)
      end

      def shutdown(timeout: nil)
        @exporter.shutdown(timeout: timeout)
      end

      private
        def redact(data)
          data.dup.tap do |copy|
            copy.attributes = @redactor.attributes(data.attributes)
            copy.events = data.events&.map { |event| OpenTelemetry::SDK::Trace::Event.new(event.name, @redactor.attributes(event.attributes), event.timestamp) }
          end
        end
    end
  end
end
