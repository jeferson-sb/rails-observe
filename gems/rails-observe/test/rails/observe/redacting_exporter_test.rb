require "test_helper"
require "opentelemetry/sdk"

class Rails::Observe::RedactingExporterTest < ActiveSupport::TestCase
  Event = OpenTelemetry::SDK::Trace::Event
  SpanData = OpenTelemetry::SDK::Trace::SpanData

  def span_data(attributes:, events: [])
    SpanData.new.tap do |data|
      data.name = "POST /orders"
      data.attributes = attributes
      data.events = events
    end
  end

  def exporting_through(redactor = Rails::Observe::Redactor.new(keys: [ "email" ]))
    inner = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
    [ Rails::Observe::RedactingExporter.new(inner, redactor), inner ]
  end

  test "exports spans with their attributes and events redacted" do
    exporter, inner = exporting_through
    event = Event.new("exception", { "exception.message" => "Email ana@example.com taken", "exception.stacktrace" => "/rails/app/a.rb:9:in 'A#b': Email ana@example.com taken (Err)" }, 1)

    exporter.export([ span_data(attributes: { "url.path" => "/reset?token=abc", "user.email" => "ana@example.com" }, events: [ event ]) ])

    exported = inner.finished_spans.sole
    assert_equal "/reset?token=[redacted]", exported.attributes["url.path"]
    assert_equal "[redacted]", exported.attributes["user.email"]
    assert_equal "Email [email] taken", exported.events.sole.attributes["exception.message"]
    assert_includes exported.events.sole.attributes["exception.stacktrace"], "/rails/app/a.rb:9:in 'A#b': Email [email] taken"
    assert_equal [ "exception", 1 ], [ exported.events.sole.name, exported.events.sole.timestamp ]
  end

  test "the spans it was given are not changed, because other processors may share them" do
    exporter, = exporting_through
    original = span_data(attributes: { "user.email" => "ana@example.com" }, events: [ Event.new("exception", { "exception.message" => "ana@example.com" }, 1) ])

    exporter.export([ original ])

    assert_equal "ana@example.com", original.attributes["user.email"]
    assert_equal "ana@example.com", original.events.first.attributes["exception.message"]
  end

  test "a span with no attributes or events is exported as it is" do
    exporter, inner = exporting_through
    data = SpanData.new
    data.name = "bare"

    exporter.export([ data ])

    assert_equal "bare", inner.finished_spans.sole.name
  end

  test "passes through the export result, the timeout, flush and shutdown" do
    calls = []
    inner = Object.new
    inner.define_singleton_method(:export) { |spans, timeout: nil| calls << [ :export, spans.size, timeout ]; :result }
    inner.define_singleton_method(:force_flush) { |timeout: nil| calls << [ :flush, timeout ]; :flushed }
    inner.define_singleton_method(:shutdown) { |timeout: nil| calls << [ :shutdown, timeout ]; :stopped }
    exporter = Rails::Observe::RedactingExporter.new(inner, Rails::Observe::Redactor.new)

    assert_equal :result, exporter.export([ span_data(attributes: {}) ], timeout: 5)
    assert_equal :flushed, exporter.force_flush(timeout: 6)
    assert_equal :stopped, exporter.shutdown(timeout: 7)
    assert_equal [ [ :export, 1, 5 ], [ :flush, 6 ], [ :shutdown, 7 ] ], calls
  end

  test "end to end with the real SDK: what the instrumentation records on its own is redacted before export" do
    exporter, inner = exporting_through(Rails::Observe::Redactor.new(drop_attributes: [ "client.address" ]))
    provider = OpenTelemetry::SDK::Trace::TracerProvider.new
    provider.add_span_processor(OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(exporter))

    provider.tracer("test").in_span("POST /signup", attributes: { "client.address" => "203.0.113.9", "url.query" => "email=ana@example.com&token=abc" }) do |span|
      span.record_exception(StandardError.new("Validation failed: ana@example.com is taken, password=hunter2"))
    end

    exported = inner.finished_spans.sole
    refute exported.attributes.key?("client.address")
    assert_equal "email=[email]&token=[redacted]", exported.attributes["url.query"]
    exception = exported.events.find { |event| event.name == "exception" }
    refute_includes exception.attributes["exception.message"], "ana@example.com"
    refute_includes exception.attributes["exception.message"], "hunter2"
    assert_equal "StandardError", exception.attributes["exception.type"]
  end
end
