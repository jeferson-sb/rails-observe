class PlaceOrder
  class Invalid < StandardError; end
  class EmptyOrder < Invalid; end
  class UnknownCoupon < Invalid; end

  Item = Data.define(:product_id, :quantity)

  def initialize(customer_email:, items:, coupon_code: nil)
    @customer_email = customer_email
    @items = items
    @coupon_code = coupon_code
  end

  def call
    raise EmptyOrder, "an order needs at least one item" if @items.empty?
    raise Invalid, "quantities must be positive" unless @items.all? { |item| item.quantity.positive? }

    products = find_products
    subtotal = @items.sum { |item| products.fetch(item.product_id).price_cents * item.quantity }
    taxable = subtotal - (subtotal * discount_percent / 100)
    order = create_order(products, total_cents: taxable + TaxCalculator.call(taxable))

    Rails.event.notify("order.placed",
      order_id: order.id, total_cents: order.total_cents, items_count: @items.size, coupon: @coupon_code.present?)
    order
  end

  private
    def find_products
      products = Product.where(id: @items.map(&:product_id)).index_by(&:id)
      missing = @items.map(&:product_id) - products.keys
      raise ActiveRecord::RecordNotFound, "unknown product ids: #{missing.join(', ')}" if missing.any?

      products
    end

    def discount_percent
      return 0 if @coupon_code.blank?

      coupon = Coupon.find_by(code: @coupon_code)
      # Fault coupon_crash: the unknown-code guard below was dropped, so an unknown coupon
      # reaches nil.percent_off and raises NoMethodError.
      return coupon.percent_off if Fault.active?(:coupon_crash)

      raise UnknownCoupon, "unknown coupon code" unless coupon

      coupon.percent_off
    end

    def create_order(products, total_cents:)
      Order.transaction do
        order = Order.create!(customer_email: @customer_email, coupon_code: @coupon_code.presence, total_cents: total_cents)
        @items.each do |item|
          product = products.fetch(item.product_id)
          order.items.create!(product: product, quantity: item.quantity, unit_price_cents: product.price_cents)
        end
        order
      end
    end
end
