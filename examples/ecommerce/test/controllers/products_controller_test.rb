require "test_helper"

class ProductsControllerTest < ActionDispatch::IntegrationTest
  test "index lists a category's products in name order, at most 20" do
    25.times { |number| create_product(name: format("Book %02d", number), category: "books") }
    create_product(name: "Toy car", category: "toys")

    Fault.with { get "/products", params: { category: "books" } }

    names = JSON.parse(response.body).map { |product| product["name"] }
    assert_response :success
    assert_equal 20, names.size
    assert_equal names.sort, names
    assert_equal "Book 00", names.first
  end

  test "index requires a category" do
    Fault.with { get "/products" }

    assert_response :bad_request
  end

  test "when slow_query is on, the listing aggregates order items across the category" do
    popular = create_product(name: "Zebra book")
    create_product(name: "Aardvark book")
    create_order(items: [ popular ])
    statements = []
    collector = ->(*, payload) { statements << payload[:sql] }

    ActiveSupport::Notifications.subscribed(collector, "sql.active_record") do
      Fault.with(:slow_query) { get "/products", params: { category: "books" } }
    end

    names = JSON.parse(response.body).map { |product| product["name"] }
    assert_equal [ "Zebra book", "Aardvark book" ], names
    assert(statements.any? { |sql| sql.include?("SUM(order_items.quantity)") })
  end

  test "when slow_query is off, the listing never touches order_items" do
    create_product(category: "books")
    statements = []
    collector = ->(*, payload) { statements << payload[:sql] }

    ActiveSupport::Notifications.subscribed(collector, "sql.active_record") do
      Fault.with { get "/products", params: { category: "books" } }
    end

    assert(statements.none? { |sql| sql.include?("order_items") })
  end
end
