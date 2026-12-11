require "test_helper"

class OrdersControllerTest < ActionDispatch::IntegrationTest
  test "index lists recent orders with their products using a constant number of queries" do
    products = Array.new(3) { create_product }
    5.times { create_order(items: products) }

    queries = count_queries do
      Fault.with { get "/orders" }
    end

    body = JSON.parse(response.body)
    assert_response :success
    assert_equal 5, body.size
    assert_equal 3, body.first["items"].size
    assert_operator queries, :<=, 4
  end

  test "when n_plus_one is on, index queries per order and per item" do
    # Distinct products per order, otherwise Rails' per-request query cache hides the repeats.
    5.times { create_order(items: Array.new(3) { create_product }) }

    queries = count_queries do
      Fault.with(:n_plus_one) { get "/orders" }
    end

    assert_response :success
    assert_operator queries, :>=, 5 + (5 * 3)
  end

  test "create places an order and returns its total" do
    product = create_product(price_cents: 1_000)

    Fault.with do
      post "/orders", params: { customer_email: "a@example.com", items: [ { product_id: product.id, quantity: 1 } ] }, as: :json
    end

    assert_response :created
    assert_equal 1_080, JSON.parse(response.body)["total_cents"]
  end

  test "create answers 422 for an unknown coupon" do
    product = create_product

    Fault.with do
      post "/orders", params: { customer_email: "a@example.com", items: [ { product_id: product.id, quantity: 1 } ], coupon_code: "NOPE" }, as: :json
    end

    assert_response :unprocessable_content
    assert_equal "unknown coupon code", JSON.parse(response.body)["error"]
  end

  test "create answers 404 for an unknown product" do
    Fault.with do
      post "/orders", params: { customer_email: "a@example.com", items: [ { product_id: 999_999, quantity: 1 } ] }, as: :json
    end

    assert_response :not_found
  end

  test "create answers 400 when required params are missing" do
    Fault.with { post "/orders", params: { items: [] }, as: :json }

    assert_response :bad_request
  end
end
