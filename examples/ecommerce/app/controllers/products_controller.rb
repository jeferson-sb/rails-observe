class ProductsController < ActionController::API
  def index
    products = Product.listing(params.require(:category)).limit(20)

    render json: products.map { |product|
      { id: product.id, name: product.name, sku: product.sku, category: product.category, price_cents: product.price_cents }
    }
  end
end
