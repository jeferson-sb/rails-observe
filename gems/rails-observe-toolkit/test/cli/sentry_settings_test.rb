require "test_helper"
require "rails_observe/toolkit/cli"

class SentrySettingsTest < Minitest::Test
  Config = RailsObserve::Toolkit::Cli::Config
  Usage = RailsObserve::Toolkit::Cli::UsageError

  def config(sentry, env: {})
    Config.new({ "service" => "shop", "backends" => { "sentry" => sentry } }, env: env)
  end

  def valid(**overrides)
    { "organization" => "acme", "project" => "shop", "token_env" => "SENTRY_AUTH_TOKEN" }.merge(overrides.transform_keys(&:to_s))
  end

  def test_without_a_sentry_section_it_is_not_configured
    plain = Config.new({ "service" => "shop" }, env: {})

    assert_nil plain.sentry
    assert_raises(Usage) { plain.sentry_headers }
  end

  def test_reads_the_organization_project_token_variable_and_a_default_url
    sentry = config(valid).sentry

    assert_equal [ "https://sentry.io", "acme", "shop", "SENTRY_AUTH_TOKEN" ], [ sentry.url, sentry.organization, sentry.project, sentry.token_env ]
  end

  def test_the_url_may_name_a_regional_or_self_hosted_server_and_the_project_is_optional
    sentry = config(valid(url: "https://de.sentry.io", project: nil)).sentry

    assert_equal [ "https://de.sentry.io", nil ], [ sentry.url, sentry.project ]
  end

  def test_the_token_becomes_a_bearer_header_only_when_asked_for
    assert_equal({ "Authorization" => "Bearer abc" }, config(valid, env: { "SENTRY_AUTH_TOKEN" => " abc " }).sentry_headers)
    assert_equal "acme", config(valid, env: {}).sentry.organization
  end

  def test_a_missing_token_names_the_variable_and_the_scope_but_never_a_value
    error = assert_raises(Usage) { config(valid, env: {}).sentry_headers }

    assert_includes error.message, "SENTRY_AUTH_TOKEN"
    assert_includes error.message, "event:read"
  end

  def test_the_token_itself_is_not_accepted_in_the_file
    error = assert_raises(Usage) { config(valid(token: "sntrys_abc123")) }

    assert_includes error.message, "unknown key"
  end

  def test_invalid_values_are_refused
    [
      { organization: nil }, { organization: "a/b" }, { organization: "" }, { project: "x y" }, { project: 3 }, { token_env: nil },
      { token_env: "not a name" }, { url: "ftp://x" }, { url: "sentry" }
    ].each { |bad| assert_raises(Usage, "expected #{bad.inspect} to be refused") { config(valid(**bad)) } }
  end

  def test_a_section_that_is_not_a_mapping_is_refused
    assert_raises(Usage) { config([ "acme" ]) }
  end

  # ---- doctor

  def run_doctor(sentry_url, env: { "SENTRY_AUTH_TOKEN" => "tok" })
    out = StringIO.new
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, Config::FILENAME), "service: shop\nbackends:\n  sentry:\n    url: #{sentry_url}\n    organization: acme\n    token_env: SENTRY_AUTH_TOKEN\n")
      status = RailsObserve::Toolkit::Cli::App.new(env: env, out: out, err: StringIO.new, cwd: dir, now: -> { Time.utc(2026, 12, 10, 12) }).run([ "doctor" ])
      [ status, out.string ]
    end
  end

  def issue_json
    [ { "id" => "1", "shortId" => "SHOP-1", "title" => "NoMethodError: boom", "count" => "3", "userCount" => 1, "project" => { "slug" => "shop" } } ]
  end

  def test_doctor_reports_sentry_reachable_with_what_it_found
    with_server(->(_request) { json_response(issue_json) }) do |server|
      status, out = run_doctor(server.url)

      assert_equal 0, status
      assert_match(/ok\s+sentry\s+reachable; found SHOP-1: NoMethodError: boom/, out)
    end
  end

  def test_doctor_says_when_there_are_no_recent_issues
    with_server(->(_request) { json_response([]) }) do |server|
      _, out = run_doctor(server.url)

      assert_match(/ok\s+sentry\s+reachable; no unresolved issues/, out)
    end
  end

  def test_doctor_fails_with_a_hint_when_the_token_is_rejected
    with_server(->(_request) { [ 401, {}, %({"detail":"Invalid token"}) ] }) do |server|
      status, out = run_doctor(server.url)

      assert_equal 1, status
      assert_match(/FAIL\s+sentry/, out)
      assert_includes out, "event:read"
      refute_includes out, "tok\n"
    end
  end

  def test_doctor_fails_naming_the_variable_when_the_token_is_not_set
    with_server do |server|
      status, out = run_doctor(server.url, env: {})

      assert_equal 1, status
      assert_includes out, "SENTRY_AUTH_TOKEN"
    end
  end
end
