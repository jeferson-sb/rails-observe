module RailsObserve
  module Toolkit
    # One structured event from the logs, normalized from the backend's format. `event` is the event name the in-app gem gives
    # it (`exception.reported`, `action_controller.request_completed`), `attributes` its payload, and `severity` is derived,
    # because the gem's events carry none: `error` for a reported exception or a 5xx response, otherwise `info`. A line that is
    # not one of the gem's events keeps its text in `body` and has no event name. `query` is the exact LogQL (or equivalent) that
    # found it, so a finding can cite it.
    LogEvent = Data.define(:time, :service, :release, :event, :severity, :trace_id, :span_id, :body, :attributes, :query, :url, :raw) do
      def error?
        severity == "error"
      end

      def to_h
        { time: time.utc.iso8601(3), service: service, release: release, event: event, severity: severity, trace_id: trace_id, span_id: span_id, attributes: attributes }
      end
    end
  end
end
