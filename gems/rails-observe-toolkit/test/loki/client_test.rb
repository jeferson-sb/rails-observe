require "test_helper"

class LokiClientTest < Minitest::Test
  def window
    Transport::TimeWindow.new(from: Time.at(1_700_000_000, 500, :nsec), to: Time.at(1_700_003_600))
  end

  def client_for(server, **options)
    Toolkit::Loki::Client.build(url: server.url, limits: Transport::Limits.default.with(retry_delay: 0), **options)
  end

  def test_query_range_sends_the_logql_window_in_nanoseconds_limit_and_newest_first
    with_server(->(_request) { json_response({ "status" => "success", "data" => { "result" => [] } }) }) do |server|
      client_for(server).query_range(query: '{service="shop"}', window: window, limit: 5)

      request = only(server.requests)
      assert_equal "/loki/api/v1/query_range", request.path
      assert_equal({ "query" => '{service="shop"}', "start" => "1700000000000000500", "end" => "1700003600000000000", "limit" => "5", "direction" => "backward" }, request.query)
    end
  end

  def test_query_range_validates_before_sending_anything
    with_server do |server|
      client = client_for(server)

      assert_raises(Toolkit::InvalidQuery) { client.query_range(query: "", window: window) }
      assert_raises(Toolkit::InvalidQuery) { client.query_range(query: "{}", window: nil) }
      assert_raises(Toolkit::InvalidQuery) { client.query_range(query: "{}", window: Transport::TimeWindow.last(7 * 24 * 3600)) }
      assert_raises(Toolkit::InvalidQuery) { client.query_range(query: "{}", window: window, limit: 10_000) }

      assert_empty server.requests
    end
  end

  def test_a_syntax_error_becomes_query_rejected_with_the_parser_message
    with_server(->(_request) { [ 400, {}, "parse error at line 1, col 1: syntax error: unexpected IDENTIFIER\n" ] }) do |server|
      error = assert_raises(Toolkit::QueryRejected) { client_for(server).query_range(query: "nope", window: window) }

      assert_includes error.message, "syntax error"
    end
  end

  def test_other_http_errors_are_not_hidden
    with_server(->(_request) { [ 500, {}, "boom" ] }) do |server|
      assert_raises(Transport::HttpError) { client_for(server).query_range(query: "{}", window: window) }
    end
  end

  def test_labels_and_label_values_are_read_with_the_window_in_nanoseconds
    with_server(->(request) { json_response({ "status" => "success", "data" => request.path.end_with?("values") ? [ "ecommerce" ] : [ "service" ] }) }) do |server|
      client = client_for(server)

      assert_equal [ "service" ], client.labels(window: window)["data"]
      assert_equal [ "ecommerce" ], client.label_values("service", window: window)["data"]
      assert_equal [ "/loki/api/v1/labels", "/loki/api/v1/label/service/values" ], server.requests.map(&:path)
      assert_equal "1700000000000000500", server.requests.first.query["start"]
    end
  end

  def test_a_label_name_that_is_not_a_name_is_refused_before_anything_is_sent
    with_server do |server|
      assert_raises(Toolkit::InvalidQuery) { client_for(server).label_values("a/../b") }
      assert_raises(Toolkit::InvalidQuery) { client_for(server).label_values("a b") }
      assert_empty server.requests
    end
  end

  def test_ready_is_true_only_for_a_200
    with_server(->(_request) { [ 200, {}, "ready" ] }) { |server| assert client_for(server).ready? }
    with_server(->(_request) { [ 503, {}, "Ingester not ready" ] }) { |server| refute client_for(server).ready? }
  end

  def test_the_client_can_only_read_pushing_logs_is_not_an_allowed_request
    allowlist = Toolkit::Loki::Client::ALLOWLIST

    assert allowlist.permit?("GET", "/loki/api/v1/query_range")
    refute allowlist.permit?("POST", "/loki/api/v1/push")
    refute allowlist.permit?("GET", "/loki/api/v1/push")
    refute allowlist.permit?("DELETE", "/loki/api/v1/delete")
    refute allowlist.permit?("GET", "/loki/api/v1/tail")
    refute allowlist.permit?("GET", "/config")
  end

  def test_extra_headers_such_as_a_tenant_are_sent
    with_server(->(_request) { json_response({ "status" => "success", "data" => { "result" => [] } }) }) do |server|
      client_for(server, headers: { "X-Scope-OrgID" => "acme" }).query_range(query: "{}", window: window)

      assert_equal "acme", only(server.requests).headers["x-scope-orgid"]
    end
  end
end
