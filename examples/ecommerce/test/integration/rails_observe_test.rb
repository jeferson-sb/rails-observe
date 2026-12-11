require "test_helper"

class RailsObserveTest < ActionDispatch::IntegrationTest
  class CapturingSubscriber
    attr_reader :events

    def initialize
      @events = []
    end

    def emit(event)
      @events << event
    end
  end

  def capture_events
    subscriber = CapturingSubscriber.new
    Rails.event.subscribe(subscriber)
    yield
  ensure
    Rails.event.unsubscribe(subscriber)
  end

  test "the Railtie applies the app's configuration" do
    observe = Rails.application.config.rails_observe

    assert_equal "ecommerce", observe.service_name
    assert_equal "test", observe.environment
    assert_includes observe.notification_spans, "tax_calculator.ecommerce"
    assert_predicate observe.release, :present?
  end

  test "an unhandled error in a request is reported with its app frame and a fingerprint" do
    product = create_product
    subscriber = CapturingSubscriber.new
    Rails.event.subscribe(subscriber)

    begin
      assert_raises(NoMethodError) do
        Fault.with(:coupon_crash) do
          post "/orders", params: { customer_email: "a@example.com", coupon_code: "NOPE", items: [ { product_id: product.id, quantity: 1 } ] }, as: :json
        end
      end
    ensure
      Rails.event.unsubscribe(subscriber)
    end

    reported = subscriber.events.find { |event| event[:name] == "exception.reported" }
    payload = reported[:payload]
    assert_equal "NoMethodError", payload[:exception_class]
    assert_includes payload[:message], "percent_off"
    assert_equal [ :app, "app/services/place_order.rb" ], payload[:top_frame].values_at(:kind, :path)
    assert_includes payload[:top_frame][:label], "discount_percent"
    assert_match(/\A\h{16}\z/, payload[:fingerprint])
    assert_equal false, payload[:handled]
    assert_equal "POST", reported[:context][:http_method]
    assert_equal "/orders", reported[:context][:path]
  end

  test "the same bug produces the same fingerprint on every request" do
    product = create_product
    subscriber = CapturingSubscriber.new
    Rails.event.subscribe(subscriber)

    begin
      2.times do
        assert_raises(NoMethodError) do
          Fault.with(:coupon_crash) do
            post "/orders", params: { customer_email: "a@example.com", coupon_code: "NOPE", items: [ { product_id: product.id, quantity: 1 } ] }, as: :json
          end
        end
      end
    ensure
      Rails.event.unsubscribe(subscriber)
    end

    fingerprints = subscriber.events.select { |event| event[:name] == "exception.reported" }.map { |event| event[:payload][:fingerprint] }
    assert_equal 2, fingerprints.size
    assert_equal 1, fingerprints.uniq.size
  end

  test "a handled error reported by app code is classified too" do
    error = begin
      raise ArgumentError, "bad input"
    rescue => raised
      raised
    end
    subscriber = CapturingSubscriber.new
    Rails.event.subscribe(subscriber)

    begin
      Rails.error.report(error, handled: true, severity: :warning)
    ensure
      Rails.event.unsubscribe(subscriber)
    end

    payload = subscriber.events.find { |event| event[:name] == "exception.reported" }[:payload]
    assert_equal [ "ArgumentError", true, :warning ], payload.values_at(:exception_class, :handled, :severity)
    assert_equal "test/integration/rails_observe_test.rb", payload[:top_frame][:path]
  end
end
