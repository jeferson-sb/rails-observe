# In-memory adapters for analyzer tests. They implement the same operations as the real ones and return
# the same value objects, so analyzers are tested on their logic without HTTP; the adapters themselves
# are tested against a fake server and the live stack.
module FakeAdapters
  T0 = Time.utc(2026, 12, 10, 12, 0, 0)

  class Metrics < RailsObserve::Toolkit::Adapters::Base
    CAPABILITIES = %i[metrics deploys].freeze

    attr_reader :calls

    def initialize(latency: [], error_rate: [], throughput: [], deploys: [])
      @data = { latency: latency, error_rate: error_rate, throughput: throughput, list_deploys: deploys }
      @calls = []
    end

    %i[latency error_rate throughput].each do |operation|
      define_method(operation) do |**arguments|
        @calls << [ operation, arguments ]
        @data.fetch(operation)
      end
    end

    def list_deploys(**arguments)
      @calls << [ :list_deploys, arguments ]
      @data.fetch(:list_deploys)
    end
  end

  class Traces < RailsObserve::Toolkit::Adapters::Base
    CAPABILITIES = %i[traces].freeze

    attr_reader :calls

    def initialize(traces: [], missing: [])
      @traces = traces
      @missing = missing
      @calls = []
    end

    def search_traces(**arguments)
      @calls << [ :search_traces, arguments ]
      @traces.first(arguments[:limit]).map do |trace|
        RailsObserve::Toolkit::TraceSummary.new(
          id: trace.id, root_service: trace.root.service, root_name: trace.root.name, start_time: trace.root.start_time,
          duration_ms: trace.root.duration_ms, matched_spans: 1, query: "{ fake traceql }", url: nil, raw: {}
        )
      end
    end

    def get_trace(id, **arguments)
      @calls << [ :get_trace, { id: id, **arguments } ]
      raise RailsObserve::Toolkit::Transport::NotFound.new(status: 404, body: "gone") if @missing.include?(id)

      @traces.find { |trace| trace.id == id }
    end
  end

  class Logs < RailsObserve::Toolkit::Adapters::Base
    CAPABILITIES = %i[logs].freeze

    attr_reader :calls

    def initialize(events: [])
      @events = events
      @calls = []
    end

    def search_logs(**arguments)
      @calls << arguments
      @events.first(arguments.fetch(:limit, 100))
    end
  end

  class Errors < RailsObserve::Toolkit::Adapters::Base
    CAPABILITIES = %i[errors].freeze

    attr_reader :calls

    # events: { issue id => ErrorEvent }; an id with no entry behaves like an event that aged out.
    def initialize(issues: [], events: {})
      @issues = issues
      @events = events
      @calls = []
    end

    def list_issues(**arguments)
      @calls << [ :list_issues, arguments ]
      @issues.first(arguments.fetch(:limit, 20))
    end

    def get_event(issue_id:, event_id: "latest")
      @calls << [ :get_event, { issue_id: issue_id, event_id: event_id } ]
      @events.fetch(issue_id) { raise RailsObserve::Toolkit::Transport::NotFound.new(status: 404, body: "gone") }
    end
  end

  module Factories
    def series(name:, labels:, values:, unit: "ms", step: 60)
      points = values.each_with_index.map { |value, index| [ T0 + (index * step), value.to_f ] }
      RailsObserve::Toolkit::MetricSeries.new(name: name, labels: labels, points: points, unit: unit, query: "fake: #{name} #{labels}", url: nil, raw: {})
    end

    def deploy(release, minutes_in:, service: "shop", before_window: false)
      RailsObserve::Toolkit::Deploy.new(
        service: service, release: release, first_seen_at: T0 + (minutes_in * 60), before_window: before_window,
        resolution_seconds: 15, query: "fake: deploys", url: nil, raw: {}
      )
    end

    # A span placed by milliseconds from the trace start.
    def span(id, name, from:, length:, parent: nil, kind: :internal, status: :unset, attributes: {}, release: "v1", events: [])
      RailsObserve::Toolkit::Span.new(
        id: id.to_s.rjust(16, "0"), parent_id: parent && parent.to_s.rjust(16, "0"), name: name, kind: kind,
        start_time: T0 + (from / 1000.0), duration_ms: length.to_f, status: status, attributes: attributes,
        resource: { "service.name" => "shop", "service.version" => release }, events: events
      )
    end

    # An "exception" span event, as OpenTelemetry records it.
    def exception_event(type, message, stacktrace = nil)
      attributes = { "exception.type" => type, "exception.message" => message, "exception.stacktrace" => stacktrace }.compact
      RailsObserve::Toolkit::SpanEvent.new(name: "exception", time: T0, attributes: attributes)
    end

    # An event as the Loki adapter returns it. `payload` is the event's attributes.
    def log_event(event, payload: {}, trace_id: nil, release: "v1", at: 0, severity: nil)
      RailsObserve::Toolkit::LogEvent.new(
        time: T0 + at, service: "shop", release: release, event: event, severity: severity || (event == "exception.reported" ? "error" : "info"),
        trace_id: trace_id, span_id: nil, body: "", attributes: payload, query: '{service="shop", event="exception.reported"}', url: nil, raw: {}
      )
    end

    def issue(id = "1234", title: "NoMethodError: boom", events: 214, users: 31, short_id: "SHOP-1")
      RailsObserve::Toolkit::Issue.new(
        id: id, short_id: short_id, title: title, culprit: "PlaceOrder#discount_percent", level: "error", status: "unresolved", platform: "ruby", event_count: events, user_count: users,
        first_seen: T0 - 3600, last_seen: T0, project: "shop", query: "is:unresolved", url: "https://sentry.io/organizations/acme/issues/#{id}/", raw: {}
      )
    end

    # Frames newest first, as the Sentry adapter returns them.
    def error_event(issue_id = "1234", exception_class: "NoMethodError", message: "boom", frames: nil, release: "v1", trace_id: nil)
      frames ||= [
        { path: "app/services/place_order.rb", line: 43, label: "discount_percent", in_app: true, module: nil },
        { path: "app/services/place_order.rb", line: 20, label: "call", in_app: true, module: nil },
        { path: "gems/rack-3.0/lib/rack.rb", line: 10, label: "call", in_app: false, module: nil }
      ]
      RailsObserve::Toolkit::ErrorEvent.new(
        id: "b" * 32, issue_id: issue_id, time: T0, exception_class: exception_class, message: message, frames: frames, release: release, environment: "production",
        trace_id: trace_id, handled: false, url: nil, raw: {}
      )
    end

    def trace(id, *spans)
      RailsObserve::Toolkit::Trace.new(id: id.to_s.rjust(32, "0"), spans: spans, url: nil, raw: {})
    end

    def window
      RailsObserve::Toolkit::Transport::TimeWindow.new(from: T0, to: T0 + 3600)
    end
  end
end

class Minitest::Test
  include FakeAdapters::Factories
end
