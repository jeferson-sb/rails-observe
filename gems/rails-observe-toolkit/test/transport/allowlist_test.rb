require "test_helper"

class AllowlistTest < Minitest::Test
  def allowlist
    Transport::Allowlist.new([ [ "GET", %r{\A/api/search\z} ], [ "GET", %r{\A/api/traces/\h{32}\z} ] ])
  end

  def test_permits_a_listed_verb_and_path
    assert allowlist.permit?("GET", "/api/search")
    assert allowlist.permit?("get", "/api/traces/#{'a' * 32}")
  end

  def test_refuses_another_verb_on_a_listed_path
    refute allowlist.permit?("POST", "/api/search")
    refute allowlist.permit?("DELETE", "/api/search")
  end

  def test_refuses_paths_that_are_not_listed
    refute allowlist.permit?("GET", "/api/admin/shutdown")
    refute allowlist.permit?("GET", "/api/search/extra")
    refute allowlist.permit?("GET", "/api/traces/not-hex")
  end

  def test_refuses_traversal_and_encoding_tricks_even_when_a_rule_would_match
    permissive = Transport::Allowlist.new([ [ "GET", %r{\A/api/.*\z} ] ])

    refute permissive.permit?("GET", "/api/../admin")
    refute permissive.permit?("GET", "/api/./search")
    refute permissive.permit?("GET", "/api/%2e%2e/admin")
    refute permissive.permit?("GET", "/api/search?q=x")
    refute permissive.permit?("GET", "/api/search#frag")
    refute permissive.permit?("GET", "/api/search\n/admin")
  end

  def test_refuses_absolute_urls_and_non_strings
    permissive = Transport::Allowlist.new([ [ "GET", %r{.*} ] ])

    refute permissive.permit?("GET", "http://evil.example/api/search")
    refute permissive.permit?("GET", "//evil.example/api/search")
    refute permissive.permit?("GET", "api/search")
    refute permissive.permit?("GET", nil)
  end

  def test_check_raises_a_forbidden_request_naming_the_endpoint
    error = assert_raises(Toolkit::Transport::ForbiddenRequest) { allowlist.check!("POST", "/api/search") }

    assert_includes error.message, "POST"
    assert_includes error.message, "/api/search"
  end
end
