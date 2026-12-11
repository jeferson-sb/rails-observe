# Idempotent. Sized so the slow_query fault is clearly measurable; override with
# PRODUCT_COUNT / ORDER_COUNT (for example `PRODUCT_COUNT=2000 bin/rails db:seed` in tests or demos).
CATEGORIES = %w[books toys garden kitchen sports].freeze
product_count = ENV.fetch("PRODUCT_COUNT", 250_000).to_i
order_count = ENV.fetch("ORDER_COUNT", 500).to_i

{ "WELCOME10" => 10, "SAVE20" => 20 }.each do |code, percent_off|
  Coupon.find_or_create_by!(code: code) { |coupon| coupon.percent_off = percent_off }
end

if Product.none?
  (1..product_count).each_slice(2_000) do |numbers|
    Product.insert_all(numbers.map { |number|
      category = CATEGORIES[number % CATEGORIES.size]
      {
        name: "#{category.capitalize} item #{number}",
        sku: format("SKU-%06d", number),
        category: category,
        description: "#{category} product number #{number}. " * 4,
        price_cents: 500 + (number * 37 % 9_500)
      }
    })
  end
end

if Order.none?
  random = Random.new(42)
  product_ids = Product.limit(500).pluck(:id)

  order_count.times do |index|
    Order.transaction do
      order = Order.create!(
        customer_email: "customer#{index}@example.com",
        total_cents: 0,
        created_at: random.rand(30.days).seconds.ago
      )
      items = product_ids.sample(random.rand(1..4), random: random)
      total = items.sum do |product_id|
        price = Product.where(id: product_id).pick(:price_cents)
        quantity = random.rand(1..3)
        order.items.create!(product_id: product_id, quantity: quantity, unit_price_cents: price)
        price * quantity
      end
      order.update!(total_cents: total)
    end
  end
end
