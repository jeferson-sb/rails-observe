class OrdersController < ActionController::API
  rescue_from PlaceOrder::Invalid do |error|
    render json: { error: error.message }, status: :unprocessable_content
  end

  rescue_from ActiveRecord::RecordNotFound do |error|
    render json: { error: error.message }, status: :not_found
  end

  def index
    orders = Order.recent.limit(50)
    # Fault n_plus_one: skipping the eager load makes the loop below query per order and per item.
    orders = orders.includes(items: :product) unless Fault.active?(:n_plus_one)

    render json: orders.map { |order| order_json(order) }
  end

  def create
    order = PlaceOrder.new(
      customer_email: params.require(:customer_email),
      items: items_param,
      coupon_code: params[:coupon_code]
    ).call

    render json: { id: order.id, total_cents: order.total_cents }, status: :created
  end

  private
    def items_param
      params.require(:items).map do |item|
        PlaceOrder::Item.new(product_id: item.require(:product_id).to_i, quantity: item.require(:quantity).to_i)
      end
    end

    def order_json(order)
      {
        id: order.id,
        customer_email: order.customer_email,
        total_cents: order.total_cents,
        items: order.items.map { |item| { product: item.product.name, quantity: item.quantity } }
      }
    end
end
