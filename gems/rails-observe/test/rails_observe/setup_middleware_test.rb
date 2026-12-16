require "test_helper"

class RailsObserve::SetupMiddlewareTest < ActiveSupport::TestCase
  class SwappedRequestId < ActionDispatch::RequestId; end

  def default_stack
    ActionDispatch::MiddlewareStack.new.tap do |stack|
      stack.use ActionDispatch::RequestId, header: "X-Request-Id"
      stack.use ActionDispatch::RemoteIp
      stack.use Rails::Rack::Logger
    end
  end

  def names(stack)
    stack.map { |middleware| middleware.klass.name }
  end

  test "the request context runs after the request id and before the logger in Rails' default stack" do
    stack = default_stack
    proxy = Rails::Configuration::MiddlewareStackProxy.new
    RailsObserve::Setup.insert_request_context(proxy)

    proxy.merge_into(stack)

    assert_equal %w[ActionDispatch::RequestId ActionDispatch::RemoteIp RailsObserve::Events::RequestContext Rails::Rack::Logger], names(stack)
  end

  test "the request context still goes in when the app swaps ActionDispatch::RequestId for a subclass of its own" do
    stack = default_stack
    proxy = Rails::Configuration::MiddlewareStackProxy.new
    proxy.swap ActionDispatch::RequestId, SwappedRequestId, header: "X-Request-Id"
    RailsObserve::Setup.insert_request_context(proxy)

    proxy.merge_into(stack)

    assert_equal %w[RailsObserve::SetupMiddlewareTest::SwappedRequestId ActionDispatch::RemoteIp RailsObserve::Events::RequestContext Rails::Rack::Logger], names(stack)
  end

  test "the request context sees the request id the swapped middleware set" do
    stack = default_stack
    proxy = Rails::Configuration::MiddlewareStackProxy.new
    proxy.swap ActionDispatch::RequestId, SwappedRequestId, header: "X-Request-Id"
    RailsObserve::Setup.insert_request_context(proxy)
    proxy.merge_into(stack)
    previous_logger = Rails.logger
    Rails.logger = Logger.new(nil)
    seen = nil
    terminal = ->(env) { seen = Rails.event.context[:request_id]; [ 200, {}, [ "ok" ] ] }
    app = stack.build(terminal)

    app.call(Rack::MockRequest.env_for("/stories", "HTTP_X_REQUEST_ID" => "abc-123"))

    assert_equal "abc-123", seen
  ensure
    Rails.logger = previous_logger
    Rails.event.clear_context
  end
end
