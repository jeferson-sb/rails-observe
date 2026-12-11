require "test_helper"

class SentryClientTest < Minitest::Test
  def window
    Transport::TimeWindow.new(from: Time.utc(2026, 12, 10, 11, 0, 0), to: Time.utc(2026, 12, 10, 12, 0, 0))
  end

  def client_for(server, organization: "acme", **options)
    Toolkit::Sentry::Client.build(url: server.url, organization: organization, headers: { "Authorization" => "Bearer secret-token" }, limits: Transport::Limits.default.with(retry_delay: 0), **options)
  end

  def test_issues_asks_the_organization_endpoint_with_the_window_query_and_a_bearer_token
    with_server(->(_request) { json_response([]) }) do |server|
      client_for(server).issues(window: window, query: "is:unresolved release:v2", project: "shop", environment: "production", sort: "freq", limit: 5)

      request = only(server.requests)
      assert_equal "/api/0/organizations/acme/issues/", request.path
      assert_equal({ "query" => "is:unresolved release:v2", "project" => "shop", "environment" => "production", "sort" => "freq", "limit" => "5", "start" => "2026-12-10T11:00:00", "end" => "2026-12-10T12:00:00" }, request.query)
      assert_equal "Bearer secret-token", request.headers["authorization"]
    end
  end

  def test_filters_that_were_not_given_are_not_sent
    with_server(->(_request) { json_response([]) }) do |server|
      client_for(server).issues(window: window, query: "is:unresolved")

      assert_equal %w[end limit query sort start], only(server.requests).query.keys.sort
    end
  end

  def test_an_issue_and_an_event_use_their_documented_paths
    with_server(->(_request) { json_response({}) }) do |server|
      client = client_for(server)
      client.issue(42)
      client.event(42)
      client.event("42", event_id: "a" * 32)

      assert_equal [ "/api/0/organizations/acme/issues/42/", "/api/0/organizations/acme/issues/42/events/latest/", "/api/0/organizations/acme/issues/42/events/#{'a' * 32}/" ], server.requests.map(&:path)
    end
  end

  def test_bad_arguments_are_refused_before_anything_is_sent
    with_server do |server|
      client = client_for(server)

      assert_raises(Toolkit::InvalidQuery) { client.issues(window: nil, query: "x") }
      assert_raises(Toolkit::InvalidQuery) { client.issues(window: window, query: "x", limit: 101) }
      assert_raises(Toolkit::InvalidQuery) { client.issues(window: window, query: "x", limit: 0) }
      assert_raises(Toolkit::InvalidQuery) { client.issues(window: window, query: "x", project: "../other") }
      assert_raises(Toolkit::InvalidQuery) { client.issue("1/../../x") }
      assert_raises(Toolkit::InvalidQuery) { client.issue("abc") }
      assert_raises(Toolkit::InvalidQuery) { client.event(1, event_id: "latest/../../delete") }
      assert_raises(Toolkit::InvalidQuery) { client_for(server, organization: "a/b") }
      assert_empty server.requests
    end
  end

  def test_the_client_can_only_read_nothing_that_changes_an_issue_is_reachable
    allowlist = Toolkit::Sentry::Client::ALLOWLIST

    assert allowlist.permit?("GET", "/api/0/organizations/acme/issues/")
    assert allowlist.permit?("GET", "/api/0/organizations/acme/issues/7/events/latest/")
    %w[PUT POST DELETE PATCH].each do |verb|
      refute allowlist.permit?(verb, "/api/0/organizations/acme/issues/7/"), "#{verb} must not be allowed"
    end
    refute allowlist.permit?("GET", "/api/0/projects/acme/shop/issues/"), "the deprecated project endpoint is not used"
    refute allowlist.permit?("GET", "/api/0/organizations/acme/members/")
    refute allowlist.permit?("GET", "/api/0/organizations/acme/issues/7/comments/")
    refute allowlist.permit?("GET", "/api/0/organizations/acme/")
  end

  def test_a_rejected_token_is_an_http_error_that_does_not_echo_the_token
    with_server(->(_request) { [ 401, {}, %({"detail":"Invalid token"}) ] }) do |server|
      error = assert_raises(Transport::HttpError) { client_for(server).issue(1) }

      assert_equal 401, error.status
      refute_includes error.message, "secret-token"
    end
  end
end
