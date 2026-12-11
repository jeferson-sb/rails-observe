require "test_helper"

class TempoClientTest < Minitest::Test
  TRACE_ID = "5b8aa5a2d2c872e8321cf37308d69df2".freeze

  def window
    Transport::TimeWindow.new(from: Time.at(1_700_000_000), to: Time.at(1_700_003_600))
  end

  def client_for(server, **options)
    Toolkit::Tempo::Client.build(url: server.url, limits: Transport::Limits.default.with(retry_delay: 0), **options)
  end

  def test_search_sends_the_traceql_query_window_and_limit
    with_server(->(_request) { json_response({ "traces" => [ { "traceID" => TRACE_ID } ] }) }) do |server|
      result = client_for(server).search(query: '{ resource.service.name = "shop" }', window: window, limit: 5)

      request = only(server.requests)
      assert_equal "/api/search", request.path
      assert_equal({ "q" => '{ resource.service.name = "shop" }', "start" => "1700000000", "end" => "1700003600", "limit" => "5" }, request.query)
      assert_equal TRACE_ID, result["traces"].first["traceID"]
    end
  end

  def test_search_validates_before_sending_anything
    with_server do |server|
      client = client_for(server)

      assert_raises(Toolkit::InvalidQuery) { client.search(query: "", window: window) }
      assert_raises(Toolkit::InvalidQuery) { client.search(query: "{}", window: nil) }
      assert_raises(Toolkit::InvalidQuery) { client.search(query: "{}", window: Transport::TimeWindow.last(7 * 24 * 3600)) }
      assert_raises(Toolkit::InvalidQuery) { client.search(query: "{}", window: window, limit: 10_000) }
      assert_raises(Toolkit::InvalidQuery) { client.search(query: "x" * 5_000, window: window) }

      assert_empty server.requests
    end
  end

  def test_search_turns_a_syntax_error_into_query_rejected_with_the_parser_message
    with_server(->(_request) { [ 400, {}, "invalid TraceQL query: parse error at line 1, col 3: syntax error\n" ] }) do |server|
      error = assert_raises(Toolkit::QueryRejected) { client_for(server).search(query: "{ nope", window: window) }

      assert_equal "invalid TraceQL query: parse error at line 1, col 3: syntax error", error.message
    end
  end

  def test_search_does_not_hide_other_http_errors
    with_server(->(_request) { [ 500, {}, "boom" ] }) do |server|
      error = assert_raises(Transport::HttpError) { client_for(server).search(query: "{}", window: window) }

      assert_equal 500, error.status
    end
  end

  def test_trace_fetches_one_trace_by_id
    with_server(->(_request) { json_response({ "batches" => [] }) }) do |server|
      result = client_for(server).trace(TRACE_ID)

      assert_equal "/api/traces/#{TRACE_ID}", only(server.requests).path
      assert_equal({ "batches" => [] }, result)
    end
  end

  def test_trace_can_narrow_the_blocks_tempo_searches_with_a_window
    with_server(->(_request) { json_response({}) }) do |server|
      client_for(server).trace(TRACE_ID, window: window)

      assert_equal({ "start" => "1700000000", "end" => "1700003600" }, only(server.requests).query)
    end
  end

  def test_trace_raises_not_found_when_tempo_does_not_have_it
    with_server(->(_request) { [ 404, {}, "trace not found" ] }) do |server|
      assert_raises(Transport::NotFound) { client_for(server).trace(TRACE_ID) }
    end
  end

  def test_trace_accepts_the_shorter_ids_tempo_returns_after_dropping_leading_zeros
    with_server(->(_request) { json_response({ "batches" => [] }) }) do |server|
      [ TRACE_ID[1..], TRACE_ID[2..], "5b8aa5a2d2c872e8" ].each { |short_id| client_for(server).trace(short_id) }

      assert_equal [ "/api/traces/#{TRACE_ID[1..]}", "/api/traces/#{TRACE_ID[2..]}", "/api/traces/5b8aa5a2d2c872e8" ], server.requests.map(&:path)
    end
  end

  def test_trace_refuses_ids_that_are_not_1_to_32_hex_characters
    with_server do |server|
      [ "", "short", "../../admin", "#{TRACE_ID}/extra", "g" * 32, "a" * 33, nil, 123 ].each do |bad|
        assert_raises(Toolkit::InvalidQuery, "expected #{bad.inspect} to be refused") { client_for(server).trace(bad) }
      end

      assert_empty server.requests
    end
  end

  def test_tags_and_tag_values
    with_server(->(request) { json_response(request.path.end_with?("/tags") ? { "tagNames" => [ "http.method" ] } : { "tagValues" => [ "GET", "POST" ] }) }) do |server|
      client = client_for(server)

      assert_equal [ "http.method" ], client.tags["tagNames"]
      assert_equal [ "GET", "POST" ], client.tag_values("span.http.method")["tagValues"]
      assert_equal [ "/api/search/tags", "/api/search/tag/span.http.method/values" ], server.requests.map(&:path)
    end
  end

  def test_tag_values_refuses_names_that_could_alter_the_path
    with_server do |server|
      [ "a/b", "a b", "../x", "", "a?b=c", nil ].each do |bad|
        assert_raises(Toolkit::InvalidQuery, "expected #{bad.inspect} to be refused") { client_for(server).tag_values(bad) }
      end

      assert_empty server.requests
    end
  end

  def test_a_body_that_is_not_json_raises_invalid_response
    with_server(->(_request) { [ 200, {}, "<html>proxy login</html>" ] }) do |server|
      error = assert_raises(Transport::InvalidResponse) { client_for(server).search(query: "{}", window: window) }

      assert_includes error.message, "proxy login"
    end
  end

  def test_ready_is_true_when_tempo_says_ready_and_false_when_it_is_still_starting
    with_server(->(_request) { [ 200, {}, "ready" ] }) { |server| assert client_for(server).ready? }
    with_server(->(_request) { [ 503, {}, "Ingester not ready" ] }) { |server| refute client_for(server).ready? }
  end

  def test_ready_still_raises_when_tempo_cannot_be_reached
    server = FakeHttpServer.new
    client = client_for(server)
    server.stop

    assert_raises(Transport::ConnectionFailed) { client.ready? }
  end

  def test_build_passes_headers_audit_log_and_budget_through
    audit = StringIO.new
    budget = Transport::CallBudget.new(max_calls: 1)

    with_server do |server|
      client = client_for(server, headers: { "X-Scope-OrgID" => "acme" }, audit_log: Transport::AuditLog.new(audit), budget: budget)
      client.ready?
      assert_raises(Transport::BudgetExceeded) { client.ready? }

      assert_equal "acme", only(server.requests).headers["x-scope-orgid"]
      assert_equal "tempo", only(audit_entries(audit))["backend"]
    end
  end

  def test_the_allowlist_covers_only_read_endpoints
    allowlist = Toolkit::Tempo::Client::ALLOWLIST

    assert allowlist.permit?("GET", "/api/search")
    refute allowlist.permit?("POST", "/api/search")
    refute allowlist.permit?("GET", "/api/status/config")
    refute allowlist.permit?("GET", "/flush")
    refute allowlist.permit?("GET", "/shutdown")
    refute allowlist.permit?("GET", "/api/echo")
  end
end
