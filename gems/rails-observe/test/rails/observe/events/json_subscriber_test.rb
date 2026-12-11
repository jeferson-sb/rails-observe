require "test_helper"
require "opentelemetry"

class Rails::Observe::Events::JsonSubscriberTest < ActiveSupport::TestCase
  test "writes one JSON line with the event name, payload, tags and context" do
    io = StringIO.new
    subscriber = Rails::Observe::Events::JsonSubscriber.new(io, build_config)
    event = {
      name: "order.placed",
      payload: { order_id: 42 },
      tags: { checkout: true },
      context: { request_id: "req-1" },
      timestamp: 1_738_964_843_208_679_035,
      source_location: { filepath: "/gems/rails/lib/x.rb", lineno: 1, label: "x" }
    }

    subscriber.emit(event)

    line = JSON.parse(io.string)
    assert io.string.end_with?("\n")
    assert_equal "order.placed", line["name"]
    assert_equal({ "order_id" => 42 }, line["payload"])
    assert_equal({ "checkout" => true }, line["tags"])
    assert_equal({ "request_id" => "req-1" }, line["context"])
    assert_equal "2025-02-07T21:47:23.208679Z", line["timestamp"]
  end

  test "stamps every line with the service, release and environment" do
    io = StringIO.new
    config = build_config(service_name: "shop", release: "a1b2c3", environment: "production")
    subscriber = Rails::Observe::Events::JsonSubscriber.new(io, config)

    subscriber.emit(name: "order.placed", payload: {}, tags: {}, context: {}, timestamp: 1)

    line = JSON.parse(io.string)
    assert_equal [ "shop", "a1b2c3", "production" ], line.values_at("service", "release", "environment")
  end

  test "serializes event objects through their serialize method" do
    io = StringIO.new
    subscriber = Rails::Observe::Events::JsonSubscriber.new(io, build_config)
    order_placed = Struct.new(:order_id) { def serialize = { order_id: order_id } }.new(7)

    subscriber.emit(name: "OrderPlaced", payload: order_placed, tags: {}, context: {}, timestamp: 1)

    assert_equal({ "order_id" => 7 }, JSON.parse(io.string)["payload"])
  end

  test "includes the source only for events emitted from app code" do
    io = StringIO.new
    subscriber = Rails::Observe::Events::JsonSubscriber.new(io, build_config(source_root: "/rails"))
    app_location = { filepath: "/rails/app/models/order.rb", lineno: 12, label: "Order#place" }
    framework_location = { filepath: "/gems/actionpack/lib/x.rb", lineno: 3, label: "x" }

    subscriber.emit(name: "a", payload: {}, tags: {}, context: {}, timestamp: 1, source_location: app_location)
    subscriber.emit(name: "b", payload: {}, tags: {}, context: {}, timestamp: 1, source_location: framework_location)

    app_line, framework_line = io.string.lines.map { |line| JSON.parse(line) }
    assert_equal "app/models/order.rb:12", app_line["source"]
    assert_not framework_line.key?("source")
  end

  test "adds trace_id and span_id when an OpenTelemetry span is active" do
    io = StringIO.new
    subscriber = Rails::Observe::Events::JsonSubscriber.new(io, build_config)
    span_context = OpenTelemetry::Trace::SpanContext.new(
      trace_id: OpenTelemetry::Trace.generate_trace_id,
      span_id: OpenTelemetry::Trace.generate_span_id
    )
    span = OpenTelemetry::Trace.non_recording_span(span_context)

    OpenTelemetry::Trace.with_span(span) do
      subscriber.emit(name: "order.placed", payload: {}, tags: {}, context: {}, timestamp: 1)
    end

    line = JSON.parse(io.string)
    assert_equal span_context.hex_trace_id, line["trace_id"]
    assert_equal span_context.hex_span_id, line["span_id"]
  end

  test "payload, tags and context are redacted with the app's filter parameters and the extra settings" do
    config = build_config.tap do |settings|
      settings.filter_parameters = [ :passw, :email, ->(_key, _value) { } ]
      settings.redaction.keys << "cpf"
    end
    io = StringIO.new
    event = {
      name: "user.signed_up",
      payload: { email: "ana@example.com", password: "hunter2", cpf: "123.456.789-00", note: "retry with token=abc", plan: "pro", count: 2 },
      tags: { checkout: true, reset_token: "abc" },
      context: { request_id: "req-1", path: "/users/ana@example.com/orders" },
      timestamp: 1
    }

    Rails::Observe::Events::JsonSubscriber.new(io, config).emit(event)

    line = JSON.parse(io.string)
    assert_equal({ "email" => "[redacted]", "password" => "[redacted]", "cpf" => "[redacted]", "note" => "retry with token=[redacted]", "plan" => "pro", "count" => 2 }, line["payload"])
    assert_equal({ "checkout" => true, "reset_token" => "[redacted]" }, line["tags"])
    assert_equal({ "request_id" => "req-1", "path" => "/users/[email]/orders" }, line["context"])
    assert_equal "user.signed_up", line["name"]
  end

  test "an exception.reported event keeps its structure and loses only the sensitive text" do
    io = StringIO.new
    payload = {
      exception_class: "ActiveRecord::RecordInvalid", message: "Validation failed: Email ana@example.com is taken", fingerprint: "5de66c9f544165f0",
      handled: false, severity: :error, source: "application.action_dispatch",
      top_frame: { kind: :app, path: "app/models/user_token.rb", line: 21, label: "UserToken#generate" },
      frames: [ { kind: :app, path: "app/models/user_token.rb", line: 21, label: "UserToken#generate", package: nil } ],
      cause: { exception_class: "SQLite3::ConstraintException", message: "UNIQUE constraint failed: users.email (ana@example.com)" }
    }

    Rails::Observe::Events::JsonSubscriber.new(io, build_config).emit(name: "exception.reported", payload: payload, tags: {}, context: {}, timestamp: 1)

    line = JSON.parse(io.string)["payload"]
    assert_equal "Validation failed: Email [email] is taken", line["message"]
    assert_equal "UNIQUE constraint failed: users.email ([email])", line.dig("cause", "message")
    assert_equal [ "5de66c9f544165f0", "application.action_dispatch", false ], line.values_at("fingerprint", "source", "handled")
    assert_equal({ "kind" => "app", "path" => "app/models/user_token.rb", "line" => 21, "label" => "UserToken#generate" }, line["top_frame"])
  end

  test "omits trace fields when no span is active" do
    io = StringIO.new
    subscriber = Rails::Observe::Events::JsonSubscriber.new(io, build_config)

    subscriber.emit(name: "order.placed", payload: {}, tags: {}, context: {}, timestamp: 1)

    line = JSON.parse(io.string)
    assert_not line.key?("trace_id")
    assert_not line.key?("span_id")
  end
end
