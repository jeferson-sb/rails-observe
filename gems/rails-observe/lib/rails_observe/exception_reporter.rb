module RailsObserve
  # Subscribes to Rails.error (unhandled request errors, job errors, anything passed to
  # Rails.error.report) and adds what the toolkit needs to explain the failure:
  # a fingerprint that survives line-number changes, the top app frame, and classified frames.
  # It emits an exception.reported event and marks the active span with the same facts.
  class ExceptionReporter
    MAX_MESSAGE_LENGTH = 500
    REQUEST_ERROR_SOURCE = "application.action_dispatch".freeze

    def initialize(config, events: Rails.event)
      @config = config
      @events = events
      @stack_frames = StackFrames.new(root: config.source_root)
    end

    def report(error, handled:, severity:, context:, source:)
      frames = @stack_frames.classify(error)
      top_frame = frames.find(&:app?) || frames.first
      fingerprint = fingerprint(error, top_frame)

      annotate_span(top_frame, fingerprint)
      @events.notify("exception.reported",
        exception_class: error.class.name,
        message: error.message.to_s.truncate(MAX_MESSAGE_LENGTH),
        fingerprint: fingerprint,
        handled: handled,
        severity: severity,
        source: source,
        http_status: http_status(error, source),
        top_frame: top_frame&.to_h,
        frames: frames.first(@config.max_frames).map(&:to_h),
        cause: cause(error))
    end

    private
      # What Rails answers a request with when this error escapes it: 404 for ActiveRecord::RecordNotFound, 422 for a failed CSRF
      # check, 500 for anything it has no mapping for. It tells a bug (5xx) from a client's mistake Rails handles by design (4xx).
      # Only for errors that came out of a request; a job error has no HTTP status.
      def http_status(error, source)
        return unless source == REQUEST_ERROR_SOURCE

        ActionDispatch::ExceptionWrapper.status_code_for_exception(error.class.name)
      end

      # Class plus top frame without its line number, so editing the file does not split an incident.
      def fingerprint(error, top_frame)
        Digest::SHA1.hexdigest([ error.class.name, top_frame&.path, top_frame&.label ].join("|"))[0, 16]
      end

      def cause(error)
        return unless error.cause

        { exception_class: error.cause.class.name, message: error.cause.message.to_s.truncate(MAX_MESSAGE_LENGTH) }
      end

      def annotate_span(top_frame, fingerprint)
        return unless defined?(OpenTelemetry::Trace)

        span = OpenTelemetry::Trace.current_span
        return unless span.recording?

        attributes = { "rails_observe.exception.fingerprint" => fingerprint }
        if top_frame
          attributes.merge!("code.filepath" => top_frame.path, "code.lineno" => top_frame.line, "code.function" => top_frame.label)
        end
        span.add_attributes(attributes.compact)
      end
  end
end
