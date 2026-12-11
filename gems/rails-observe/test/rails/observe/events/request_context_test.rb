require "test_helper"
require "action_dispatch"
require "rack/mock_request"

class Rails::Observe::Events::RequestContextTest < ActiveSupport::TestCase
  test "sets the request id, method and path on the event context while the app runs" do
    seen = nil
    app = ->(_env) { seen = Rails.event.context.dup; [ 200, {}, [ "ok" ] ] }
    env = Rack::MockRequest.env_for("/orders?token=abc", method: "POST", "action_dispatch.request_id" => "req-123")

    begin
      Rails::Observe::Events::RequestContext.new(app).call(env)
    ensure
      Rails.event.clear_context
    end

    assert_equal "req-123", seen[:request_id]
    assert_equal "POST", seen[:http_method]
    assert_equal "/orders", seen[:path]
  end

  test "passes the response through unchanged" do
    app = ->(_env) { [ 201, { "x-test" => "1" }, [ "body" ] ] }
    env = Rack::MockRequest.env_for("/orders", "action_dispatch.request_id" => "req-1")

    begin
      response = Rails::Observe::Events::RequestContext.new(app).call(env)
    ensure
      Rails.event.clear_context
    end

    assert_equal [ 201, { "x-test" => "1" }, [ "body" ] ], response
  end
end
