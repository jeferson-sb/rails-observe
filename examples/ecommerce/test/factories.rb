# Plain factory helpers: each test builds only what it needs, so setup stays visible in the test.
module Factories
  def create_product(**overrides)
    number = (@product_sequence = (@product_sequence || 0) + 1)
    Product.create!({
      name: "Product #{number}", sku: "SKU-#{SecureRandom.hex(4)}-#{number}", category: "books", price_cents: 1_000
    }.merge(overrides))
  end

  def create_coupon(**overrides)
    Coupon.create!({ code: "SAVE#{SecureRandom.hex(3)}", percent_off: 10 }.merge(overrides))
  end

  def create_order(items: [], **overrides)
    order = Order.create!({ customer_email: "buyer@example.com", total_cents: 0 }.merge(overrides))
    items.each { |product| order.items.create!(product: product, quantity: 1, unit_price_cents: product.price_cents) }
    order
  end

  # Runs the block and returns how many SQL statements it issued (cached and schema lookups excluded).
  def count_queries(&block)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:cached] || payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    count
  end
end
