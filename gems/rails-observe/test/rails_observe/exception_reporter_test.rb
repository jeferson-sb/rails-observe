require "test_helper"
require "opentelemetry/sdk"

class RailsObserve::ExceptionReporterTest < ActiveSupport::TestCase
  class CapturingSubscriber
    attr_reader :events

    def initialize
      @events = []
    end

    def emit(event)
      @events << event
    end
  end

  def exception_at(*lines, message: "boom", cause: nil)
    error = StandardError.new(message)
    error.set_backtrace(lines)
    error.define_singleton_method(:cause) { cause } if cause
    error
  end

  def report(error, config: build_config, source: "application.action_dispatch")
    subscriber = CapturingSubscriber.new
    reporter = RailsObserve::ExceptionReporter.new(config, events: ActiveSupport::EventReporter.new(subscriber))
    reporter.report(error, handled: false, severity: :error, context: {}, source: source)
    subscriber.events.sole
  end

  test "emits exception.reported with the class, message, flags and classified frames" do
    error = exception_at(
      "/usr/local/bundle/ruby/3.4.0/gems/activerecord-8.1.4.1/lib/active_record/base.rb:1:in 'find'",
      "/rails/app/services/place_order.rb:43:in 'PlaceOrder#discount_percent'"
    )

    event = report(error)

    payload = event[:payload]
    assert_equal "exception.reported", event[:name]
    assert_equal [ "StandardError", "boom", false, :error, "application.action_dispatch" ],
      payload.values_at(:exception_class, :message, :handled, :severity, :source)
    assert_equal [ :gem, :app ], payload[:frames].map { |frame| frame[:kind] }
  end

  class Gone < StandardError; end

  test "a request error carries the HTTP status Rails answers it with" do
    error = ActionController::RoutingError.new("No route matches [GET] \"/nope\"")

    status = report(error)[:payload][:http_status]

    assert_equal 404, status
  end

  test "a request error Rails does not map to a status is a 500" do
    error = exception_at("/rails/app/models/story.rb:1:in 'Story#boom'")

    status = report(error)[:payload][:http_status]

    assert_equal 500, status
  end

  test "the status follows the app's own rescue_responses" do
    ActionDispatch::ExceptionWrapper.rescue_responses["RailsObserve::ExceptionReporterTest::Gone"] = :gone
    error = Gone.new("it is gone")

    status = report(error)[:payload][:http_status]

    assert_equal 410, status
  ensure
    ActionDispatch::ExceptionWrapper.rescue_responses.delete("RailsObserve::ExceptionReporterTest::Gone")
  end

  test "an error that did not come from a request has no HTTP status" do
    error = exception_at("/rails/app/jobs/import_job.rb:5:in 'ImportJob#perform'")

    payload = report(error, source: "application.active_job")[:payload]

    assert_nil payload[:http_status]
  end

  test "the top frame is the first app frame, not the first frame" do
    error = exception_at(
      "/usr/local/bundle/ruby/3.4.0/gems/activerecord-8.1.4.1/lib/active_record/base.rb:1:in 'find'",
      "/rails/app/services/place_order.rb:43:in 'PlaceOrder#discount_percent'"
    )

    top_frame = report(error)[:payload][:top_frame]

    assert_equal [ :app, "app/services/place_order.rb", 43 ], top_frame.values_at(:kind, :path, :line)
  end

  test "falls back to the first frame when no frame is app code" do
    error = exception_at("/usr/local/bundle/ruby/3.4.0/gems/rack-3.1.8/lib/rack.rb:9:in 'call'")

    top_frame = report(error)[:payload][:top_frame]

    assert_equal "rack-3.1.8", top_frame[:package]
  end

  test "the fingerprint ignores line numbers but not the class or the frame" do
    moved = report(exception_at("/rails/app/services/place_order.rb:99:in 'PlaceOrder#discount_percent'"))[:payload][:fingerprint]
    original = report(exception_at("/rails/app/services/place_order.rb:43:in 'PlaceOrder#discount_percent'"))[:payload][:fingerprint]
    other_method = report(exception_at("/rails/app/services/place_order.rb:43:in 'PlaceOrder#call'"))[:payload][:fingerprint]

    assert_equal original, moved
    assert_not_equal original, other_method
    assert_match(/\A\h{16}\z/, original)
  end

  test "truncates long messages" do
    error = exception_at("/rails/app/models/order.rb:1:in 'save'", message: "x" * 2_000)

    message = report(error)[:payload][:message]

    assert_operator message.length, :<=, RailsObserve::ExceptionReporter::MAX_MESSAGE_LENGTH
  end

  test "includes the cause" do
    cause = KeyError.new("missing key")
    error = exception_at("/rails/app/models/order.rb:1:in 'save'", cause: cause)

    assert_equal({ exception_class: "KeyError", message: "missing key" }, report(error)[:payload][:cause])
  end

  test "keeps at most max_frames frames" do
    lines = Array.new(10) { |index| "/rails/app/models/order.rb:#{index + 1}:in 'save'" }

    frames = report(exception_at(*lines), config: build_config(max_frames: 3))[:payload][:frames]

    assert_equal 3, frames.size
  end

  test "marks the active span with the fingerprint and the top app frame" do
    exporter = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
    provider = OpenTelemetry::SDK::Trace::TracerProvider.new
    provider.add_span_processor(OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(exporter))
    error = exception_at("/rails/app/services/place_order.rb:43:in 'PlaceOrder#discount_percent'")

    provider.tracer("test").in_span("POST /orders") { report(error) }

    attributes = exporter.finished_spans.sole.attributes
    assert_match(/\A\h{16}\z/, attributes["rails_observe.exception.fingerprint"])
    assert_equal [ "app/services/place_order.rb", 43, "PlaceOrder#discount_percent" ],
      attributes.values_at("code.filepath", "code.lineno", "code.function")
  end

  test "does not fail when there is no active span" do
    error = exception_at("/rails/app/models/order.rb:1:in 'save'")

    assert_nothing_raised { report(error) }
  end
end
