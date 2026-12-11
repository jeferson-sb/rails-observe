require "test_helper"

class PlaceOrderTest < ActiveSupport::TestCase
  test "places an order with items, discount and tax" do
    product = create_product(price_cents: 1_000)
    coupon = create_coupon(percent_off: 10)
    items = [ PlaceOrder::Item.new(product_id: product.id, quantity: 2) ]

    order = Fault.with do
      PlaceOrder.new(customer_email: "a@example.com", items: items, coupon_code: coupon.code).call
    end

    # 2 x 10.00 = 20.00, minus 10% = 18.00, plus 8% tax = 19.44
    assert_equal 1_944, order.total_cents
    assert_equal [ [ product.id, 2, 1_000 ] ], order.items.map { |item| [ item.product_id, item.quantity, item.unit_price_cents ] }
  end

  test "reports an order.placed event without the customer's email" do
    product = create_product
    items = [ PlaceOrder::Item.new(product_id: product.id, quantity: 1) ]
    events = []
    subscriber = Object.new.tap { |object| object.define_singleton_method(:emit) { |event| events << event } }
    Rails.event.subscribe(subscriber)

    begin
      Fault.with { PlaceOrder.new(customer_email: "secret@example.com", items: items).call }
    ensure
      Rails.event.unsubscribe(subscriber)
    end

    placed = events.find { |event| event[:name] == "order.placed" }
    assert_equal 1, placed[:payload][:items_count]
    assert_not_includes placed[:payload].to_s, "secret@example.com"
  end

  test "rejects an unknown coupon code" do
    product = create_product
    items = [ PlaceOrder::Item.new(product_id: product.id, quantity: 1) ]

    assert_raises(PlaceOrder::UnknownCoupon) do
      Fault.with { PlaceOrder.new(customer_email: "a@example.com", items: items, coupon_code: "NOPE").call }
    end
    assert_equal 0, Order.count
  end

  test "rejects an empty order and non-positive quantities" do
    product = create_product

    Fault.with do
      assert_raises(PlaceOrder::EmptyOrder) { PlaceOrder.new(customer_email: "a@example.com", items: []).call }
      assert_raises(PlaceOrder::Invalid) do
        PlaceOrder.new(customer_email: "a@example.com", items: [ PlaceOrder::Item.new(product_id: product.id, quantity: 0) ]).call
      end
    end
  end

  test "raises RecordNotFound for unknown products" do
    items = [ PlaceOrder::Item.new(product_id: 999_999, quantity: 1) ]

    assert_raises(ActiveRecord::RecordNotFound) do
      Fault.with { PlaceOrder.new(customer_email: "a@example.com", items: items).call }
    end
  end

  test "when coupon_crash is on, an unknown coupon raises NoMethodError instead of a validation error" do
    product = create_product
    items = [ PlaceOrder::Item.new(product_id: product.id, quantity: 1) ]

    error = assert_raises(NoMethodError) do
      Fault.with(:coupon_crash) { PlaceOrder.new(customer_email: "a@example.com", items: items, coupon_code: "NOPE").call }
    end

    assert_includes error.message, "percent_off"
  end

  test "when slow_checkout is on, the tax calculation takes at least 300 ms" do
    product = create_product
    items = [ PlaceOrder::Item.new(product_id: product.id, quantity: 1) ]
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    Fault.with(:slow_checkout) { PlaceOrder.new(customer_email: "a@example.com", items: items).call }

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :>=, 0.3
  end
end
