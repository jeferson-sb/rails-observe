class Product < ApplicationRecord
  has_many :order_items, dependent: :restrict_with_error

  validates :name, :sku, :category, presence: true
  validates :price_cents, numericality: { only_integer: true, greater_than: 0 }

  # A category's products in name order, served straight from the (category, name) index.
  def self.listing(category)
    products = where(category: category)

    # Fault slow_query: stands in for a release that added "most popular first" ranking by
    # joining and aggregating order_items across the whole category on every request.
    return popular_first(products) if Fault.active?(:slow_query)

    products.order(:name)
  end

  def self.popular_first(products)
    products.left_joins(:order_items).group("products.id")
      .order(Arel.sql("COALESCE(SUM(order_items.quantity), 0) DESC, products.name"))
  end
  private_class_method :popular_first
end
