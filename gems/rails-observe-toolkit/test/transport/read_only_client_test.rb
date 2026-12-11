require "test_helper"

class ReadOnlyClientTest < Minitest::Test
  ALLOWLIST = Transport::Allowlist.new([ [ "GET", %r{\A/data\z} ] ])

  def limits(**overrides)
    Transport::Limits.default.with(retry_delay: 0, **overrides)
  end

  def client_for(server, **overrides)
    options = { base_url: server.url, backend: "fake", allowlist: ALLOWLIST, limits: limits }
    Transport::ReadOnlyClient.new(**options.merge(overrides))
  end

  def test_get_returns_the_status_body_and_duration
    with_server(->(_request) { json_response({ "ok" => true }) }) do |server|
      response = client_for(server).get("/data")

      assert_equal 200, response.status
      assert_equal({ "ok" => true }, JSON.parse(response.body))
      assert_kind_of Float, response.duration_ms
    end
  end

  def test_sends_accept_user_agent_and_the_configured_headers
    with_server do |server|
      client_for(server, headers: { "X-Scope-OrgID" => "acme", "Authorization" => "Bearer token" }).get("/data")

      headers = only(server.requests).headers
      assert_equal "application/json", headers["accept"]
      assert_equal "rails-observe-toolkit/#{Toolkit::VERSION}", headers["user-agent"]
      assert_equal "acme", headers["x-scope-orgid"]
      assert_equal "Bearer token", headers["authorization"]
    end
  end

  def test_encodes_params_drops_nils_and_repeats_array_params
    with_server do |server|
      client_for(server).get("/data", "q" => "{ a = \"b c\" }", "skip" => nil, "match[]" => [ "up", "down" ], "limit" => 5)

      assert_equal [ [ "q", "{ a = \"b c\" }" ], [ "match[]", "up" ], [ "match[]", "down" ], [ "limit", "5" ] ], only(server.requests).query_pairs
    end
  end

  def test_keeps_a_path_prefix_in_the_base_url
    with_server do |server|
      client_for(server, base_url: "#{server.url}/tempo/").get("/data")

      assert_equal "/tempo/data", only(server.requests).path
    end
  end

  def test_refuses_a_path_off_the_allowlist_without_touching_the_network
    with_server do |server|
      assert_raises(Transport::ForbiddenRequest) { client_for(server).get("/admin") }
      assert_raises(Transport::ForbiddenRequest) { client_for(server).get("/data/../admin") }

      assert_empty server.requests
    end
  end

  def test_has_no_way_to_send_anything_but_a_get
    with_server do |server|
      client = client_for(server)

      %i[post put patch delete head request].each { |verb| refute_respond_to client, verb }
    end
  end

  def test_a_404_raises_not_found_with_the_body
    with_server(->(_request) { [ 404, {}, "trace not found" ] }) do |server|
      error = assert_raises(Transport::NotFound) { client_for(server).get("/data") }

      assert_equal [ 404, "trace not found" ], [ error.status, error.body ]
      assert_equal 1, server.requests.size
    end
  end

  def test_a_400_raises_http_error_and_is_not_retried
    with_server(->(_request) { [ 400, {}, "bad query" ] }) do |server|
      error = assert_raises(Transport::HttpError) { client_for(server).get("/data") }

      assert_equal 400, error.status
      assert_equal 1, server.requests.size
    end
  end

  def test_a_500_is_not_retried
    with_server(->(_request) { [ 500, {}, "boom" ] }) do |server|
      assert_raises(Transport::HttpError) { client_for(server).get("/data") }

      assert_equal 1, server.requests.size
    end
  end

  def test_a_503_is_retried_once_and_a_later_success_is_returned
    attempts = 0
    handler = ->(_request) { (attempts += 1) == 1 ? [ 503, {}, "warming up" ] : json_response({ "ok" => true }) }
    audit = StringIO.new

    with_server(handler) do |server|
      response = client_for(server, audit_log: Transport::AuditLog.new(audit)).get("/data")

      assert_equal 200, response.status
      assert_equal 2, server.requests.size
      assert_equal 2, only(audit_entries(audit))["attempts"]
    end
  end

  def test_a_503_that_persists_raises_after_the_retry
    with_server(->(_request) { [ 503, {}, "down" ] }) do |server|
      error = assert_raises(Transport::HttpError) { client_for(server).get("/data") }

      assert_equal 503, error.status
      assert_equal 2, server.requests.size
    end
  end

  def test_a_refused_connection_raises_connection_failed_after_the_retry
    server = FakeHttpServer.new
    client = client_for(server)
    server.stop

    error = assert_raises(Transport::ConnectionFailed) { client.get("/data") }

    assert_includes error.message, "fake"
  end

  def test_a_slow_backend_raises_a_timeout_and_is_not_retried
    slow = lambda do |_request|
      sleep 1
      [ 200, {}, "{}" ]
    end

    with_server(slow) do |server|
      client = client_for(server, limits: limits(read_timeout: 0.2))

      assert_raises(Transport::RequestTimeout) { client.get("/data") }
      assert_equal 1, server.requests.size
    end
  end

  def test_redirects_are_errors_and_are_not_followed
    with_server(->(_request) { [ 302, { "Location" => "http://169.254.169.254/latest/meta-data" }, "" ] }) do |server|
      error = assert_raises(Transport::HttpError) { client_for(server).get("/data") }

      assert_equal 302, error.status
      assert_equal 1, server.requests.size
    end
  end

  def test_refuses_a_response_that_announces_more_than_the_limit
    with_server(->(_request) { [ 200, { "Content-Length" => "10000000" }, "x" ] }) do |server|
      assert_raises(Transport::ResponseTooLarge) { client_for(server, limits: limits(max_response_bytes: 1_000)).get("/data") }
    end
  end

  def test_stops_reading_a_streamed_response_that_passes_the_limit
    streamed = ->(socket) { 100.times { socket.write("x" * 1_000) } }

    with_server(->(_request) { [ 200, {}, streamed ] }) do |server|
      error = assert_raises(Transport::ResponseTooLarge) { client_for(server, limits: limits(max_response_bytes: 10_000)).get("/data") }

      assert_includes error.message, "10000"
    end
  end

  def test_a_response_exactly_at_the_limit_is_accepted
    with_server(->(_request) { [ 200, {}, "x" * 1_000 ] }) do |server|
      response = client_for(server, limits: limits(max_response_bytes: 1_000)).get("/data")

      assert_equal 1_000, response.body.bytesize
    end
  end

  def test_invalid_utf8_in_a_body_is_scrubbed
    with_server(->(_request) { [ 200, {}, "ok \xFF\xFE end".b ] }) do |server|
      body = client_for(server).get("/data").body

      assert body.valid_encoding?
      assert_includes body, "ok"
    end
  end

  def test_the_budget_is_spent_per_call_and_refuses_before_the_network
    with_server do |server|
      client = client_for(server, budget: Transport::CallBudget.new(max_calls: 2))

      2.times { client.get("/data") }
      assert_raises(Transport::BudgetExceeded) { client.get("/data") }

      assert_equal 2, server.requests.size
    end
  end

  def test_a_forbidden_request_does_not_spend_budget
    budget = Transport::CallBudget.new(max_calls: 1)

    with_server do |server|
      assert_raises(Transport::ForbiddenRequest) { client_for(server, budget: budget).get("/admin") }

      assert_equal 0, budget.used
    end
  end

  def test_retries_do_not_spend_extra_budget
    attempts = 0
    handler = ->(_request) { (attempts += 1) == 1 ? [ 503, {}, "" ] : json_response({}) }
    budget = Transport::CallBudget.new(max_calls: 5)

    with_server(handler) do |server|
      client_for(server, budget: budget).get("/data")

      assert_equal 1, budget.used
    end
  end

  def test_the_audit_log_records_the_call_without_credentials
    audit = StringIO.new

    with_server(->(_request) { json_response({ "ok" => true }) }) do |server|
      client_for(server, audit_log: Transport::AuditLog.new(audit), headers: { "Authorization" => "Bearer s3cret" }).get("/data", "q" => "up", "skip" => nil)
    end

    entry = only(audit_entries(audit))
    assert_equal [ "fake", "GET", "/data", { "q" => "up" }, 200, 1 ], entry.values_at("backend", "method", "path", "params", "status", "attempts")
    assert_operator entry["bytes"], :>, 0
    assert_kind_of Numeric, entry["duration_ms"]
    assert_nil entry["error"]
    refute_includes audit.string, "s3cret"
  end

  def test_the_audit_log_records_failures
    audit = StringIO.new

    with_server(->(_request) { [ 400, {}, "bad query" ] }) do |server|
      assert_raises(Transport::HttpError) { client_for(server, audit_log: Transport::AuditLog.new(audit)).get("/data") }
    end

    entry = only(audit_entries(audit))
    assert_equal 400, entry["status"]
    assert_includes entry["error"], "HttpError"
    assert_includes entry["error"], "bad query"
  end

  def test_a_call_refused_by_the_allowlist_is_not_audited_as_a_backend_call
    audit = StringIO.new

    with_server do |server|
      assert_raises(Transport::ForbiddenRequest) { client_for(server, audit_log: Transport::AuditLog.new(audit)).get("/admin") }
    end

    assert_empty audit.string
  end

  def test_rejects_base_urls_that_are_not_plain_http_urls
    [ "ftp://example.com", "not a url", "http://", "http://user:pass@example.com", nil ].each do |bad|
      assert_raises(ArgumentError, "expected #{bad.inspect} to be refused") do
        Transport::ReadOnlyClient.new(base_url: bad, backend: "fake", allowlist: ALLOWLIST)
      end
    end
  end
end
