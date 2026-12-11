require "test_helper"

class EventRequestContextTest < ActionDispatch::IntegrationTest
  class CapturingSubscriber
    attr_reader :events

    def initialize
      @events = []
    end

    def emit(event)
      @events << event
    end
  end

  test "events emitted during a request carry its request id, method and path" do
    subscriber = CapturingSubscriber.new
    Rails.event.subscribe(subscriber)

    begin
      get "/up"
    ensure
      Rails.event.unsubscribe(subscriber)
    end

    request_id = response.headers["X-Request-Id"]
    started = subscriber.events.find { |event| event[:name] == "action_controller.request_started" }
    completed = subscriber.events.find { |event| event[:name] == "action_controller.request_completed" }
    expected_context = { request_id: request_id, http_method: "GET", path: "/up" }
    assert_equal expected_context, started[:context]
    assert_equal expected_context, completed[:context]
    assert_equal 200, completed[:payload][:status]
  end

  test "context does not leak into events emitted after the request" do
    subscriber = CapturingSubscriber.new
    Rails.event.subscribe(subscriber)

    begin
      get "/up"
      Rails.event.notify("test.after_request")
    ensure
      Rails.event.unsubscribe(subscriber)
    end

    after = subscriber.events.find { |event| event[:name] == "test.after_request" }
    assert_empty after[:context]
  end
end
