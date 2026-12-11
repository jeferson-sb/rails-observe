require "test_helper"

class PrometheusClientTest < Minitest::Test
  def window
    Transport::TimeWindow.new(from: Time.at(1_700_000_000), to: Time.at(1_700_003_600))
  end

  def success(data, **extra)
    json_response({ "status" => "success", "data" => data }.merge(extra))
  end

  def client_for(server, **options)
    Toolkit::Prometheus::Client.build(url: server.url, limits: Transport::Limits.default.with(retry_delay: 0), **options)
  end

  def test_query_sends_the_expression_and_returns_the_envelope
    result_data = { "resultType" => "vector", "result" => [ { "metric" => { "job" => "tempo" }, "value" => [ 1_700_000_000, "1" ] } ] }

    with_server(->(_request) { success(result_data) }) do |server|
      envelope = client_for(server).query(expression: "up")

      request = only(server.requests)
      assert_equal "/api/v1/query", request.path
      assert_equal({ "query" => "up" }, request.query)
      assert_equal result_data, envelope["data"]
    end
  end

  def test_query_can_be_evaluated_at_a_given_time
    with_server(->(_request) { success({ "result" => [] }) }) do |server|
      client_for(server).query(expression: "up", at: Time.at(1_700_000_000))

      assert_equal "1700000000.0", only(server.requests).query["time"]
    end
  end

  def test_query_range_sends_window_and_step
    with_server(->(_request) { success({ "resultType" => "matrix", "result" => [] }) }) do |server|
      client_for(server).query_range(expression: "rate(x[1m])", window: window, step: 60)

      assert_equal(
        { "query" => "rate(x[1m])", "start" => "1700000000.0", "end" => "1700003600.0", "step" => "60" },
        only(server.requests).query
      )
    end
  end

  def test_query_range_validates_before_sending_anything
    with_server do |server|
      client = client_for(server)

      assert_raises(Toolkit::InvalidQuery) { client.query_range(expression: "up", window: window, step: 1) } # 3600 points
      assert_raises(Toolkit::InvalidQuery) { client.query_range(expression: "up", window: window, step: 0) }
      assert_raises(Toolkit::InvalidQuery) { client.query_range(expression: "up", window: Transport::TimeWindow.last(7 * 24 * 3600), step: 3600) }
      assert_raises(Toolkit::InvalidQuery) { client.query_range(expression: "", window: window, step: 60) }
      assert_raises(Toolkit::InvalidQuery) { client.query(expression: "x" * 5_000) }

      assert_empty server.requests
    end
  end

  def test_a_rejected_query_raises_query_rejected_with_prometheus_own_message
    body = { "status" => "error", "errorType" => "bad_data", "error" => "1:4: parse error: unexpected end of input" }

    with_server(->(_request) { json_response(body, status: 400) }) do |server|
      error = assert_raises(Toolkit::QueryRejected) { client_for(server).query(expression: "rate(") }

      assert_equal "bad_data: 1:4: parse error: unexpected end of input", error.message
      assert_equal 1, server.requests.size
    end
  end

  def test_a_422_for_an_expensive_query_is_also_query_rejected
    body = { "status" => "error", "errorType" => "execution", "error" => "query processing would load too many samples" }

    with_server(->(_request) { json_response(body, status: 422) }) do |server|
      error = assert_raises(Toolkit::QueryRejected) { client_for(server).query(expression: "up") }

      assert_includes error.message, "too many samples"
    end
  end

  def test_a_200_with_an_error_status_is_still_a_rejection
    with_server(->(_request) { json_response({ "status" => "error", "errorType" => "timeout", "error" => "query timed out" }) }) do |server|
      assert_raises(Toolkit::QueryRejected) { client_for(server).query(expression: "up") }
    end
  end

  def test_a_400_that_is_not_json_still_raises_query_rejected_with_the_text
    with_server(->(_request) { [ 400, {}, "bad request: nope" ] }) do |server|
      error = assert_raises(Toolkit::QueryRejected) { client_for(server).query(expression: "up") }

      assert_equal "bad request: nope", error.message
    end
  end

  def test_other_http_errors_are_not_reported_as_rejections
    with_server(->(_request) { [ 500, {}, "boom" ] }) do |server|
      assert_raises(Transport::HttpError) { client_for(server).query(expression: "up") }
    end
  end

  def test_warnings_are_kept_in_the_envelope
    with_server(->(_request) { success({ "result" => [] }, "warnings" => [ "PromQL info: metric might not be a counter" ]) }) do |server|
      envelope = client_for(server).query(expression: "up")

      assert_equal [ "PromQL info: metric might not be a counter" ], envelope["warnings"]
    end
  end

  def test_label_values_with_a_selector_and_window
    with_server(->(_request) { success([ "GET /orders", "POST /orders" ]) }) do |server|
      envelope = client_for(server).label_values("span_name", match: 'traces_spanmetrics_calls_total{service="shop"}', window: window)

      request = only(server.requests)
      assert_equal "/api/v1/label/span_name/values", request.path
      assert_equal 'traces_spanmetrics_calls_total{service="shop"}', request.query["match[]"]
      assert_equal "1700000000", request.query["start"]
      assert_equal [ "GET /orders", "POST /orders" ], envelope["data"]
    end
  end

  def test_label_values_refuses_names_that_could_alter_the_path
    with_server do |server|
      [ "a/b", "a-b", "../x", "", "1abc", "a b", nil ].each do |bad|
        assert_raises(Toolkit::InvalidQuery, "expected #{bad.inspect} to be refused") { client_for(server).label_values(bad) }
      end

      assert_empty server.requests
    end
  end

  def test_ready_is_true_when_prometheus_is_ready_and_false_while_it_starts
    with_server(->(_request) { [ 200, {}, "Prometheus Server is Ready.\n" ] }) { |server| assert client_for(server).ready? }
    with_server(->(_request) { [ 503, {}, "Service Unavailable" ] }) { |server| refute client_for(server).ready? }
  end

  def test_a_body_that_is_not_json_raises_invalid_response
    with_server(->(_request) { [ 200, {}, "<html>" ] }) do |server|
      assert_raises(Transport::InvalidResponse) { client_for(server).query(expression: "up") }
    end
  end

  def test_the_allowlist_covers_only_query_endpoints_never_the_admin_api
    allowlist = Toolkit::Prometheus::Client::ALLOWLIST

    assert allowlist.permit?("GET", "/api/v1/query")
    assert allowlist.permit?("GET", "/api/v1/query_range")
    refute allowlist.permit?("POST", "/api/v1/query")
    refute allowlist.permit?("GET", "/api/v1/admin/tsdb/snapshot")
    refute allowlist.permit?("PUT", "/api/v1/admin/tsdb/delete_series")
    refute allowlist.permit?("POST", "/-/quit")
    refute allowlist.permit?("POST", "/-/reload")
    refute allowlist.permit?("GET", "/api/v1/status/config")
  end
end
