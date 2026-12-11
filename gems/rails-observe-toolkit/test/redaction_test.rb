require "test_helper"
require "timeout"

class RedactionPolicyTest < Minitest::Test
  Policy = RailsObserve::Toolkit::Redaction::Policy

  def policy(**options)
    Policy.new(**options)
  end

  def test_hides_emails_unless_turned_off
    assert_equal "Validation failed: [email] is taken", policy.text("Validation failed: ana.silva+x@example.co.uk is taken")
    assert_equal "ana@example.com", policy(emails: false).text("ana@example.com")
  end

  def test_hides_bearer_tokens_and_credentials_in_urls
    assert_equal "failed with Bearer [redacted]", policy.text("failed with Bearer eyJhbGciOiJIUzI1NiJ9.abc-def==")
    assert_equal "postgres://[redacted]@db:5432/shop", policy.text("postgres://admin:s3cret@db:5432/shop")
  end

  def test_hides_the_value_after_a_sensitive_name_in_the_common_forms
    {
      "password=hunter2 failed" => "password=[redacted] failed",
      "login: password: hunter2, retry" => "login: password: [redacted], retry",
      %({"token":"abc123","page":1}) => %({"token":[redacted],"page":1}),
      %(API_KEY = "sk-live-123456") => %(API_KEY = [redacted]),
      "GET /reset?token=abc123&page=2" => "GET /reset?token=[redacted]&page=2",
      "email: ana@example.com" => "email: [redacted]"
    }.each { |input, expected| assert_equal expected, policy.text(input), "for #{input.inspect}" }
  end

  def test_ordinary_text_is_left_alone
    [
      "undefined method 'percent_off' for nil", "Couldn't find Product with 'id'=100027", "POST /orders is #1 slowest: typical p95 400 ms",
      "SELECT \"products\".* FROM \"products\" WHERE \"products\".\"id\" = ?", "traces_spanmetrics_calls_total{span_kind=\"SPAN_KIND_SERVER\", service=\"shop\"}"
    ].each { |text| assert_equal text, policy.text(text) }
  end

  def test_file_names_with_a_sensitive_word_are_not_mistaken_for_values
    [ "/rails/app/models/user_token.rb:21:in 'UserToken#generate'", "app/services/secret_santa.rb:7", "app/views/passwords/reset.html.erb:3" ].each do |frame|
      assert_equal frame, policy.text(frame)
    end
  end

  def test_extra_keys_and_patterns_from_the_settings
    custom = policy(keys: [ "cpf" ], patterns: [ /\b\d{3}\.\d{3}\.\d{3}-\d{2}\b/ ])

    assert_equal "cpf=[redacted]", custom.text("cpf=12345678900")
    assert_equal "document [redacted] rejected", custom.text("document 123.456.789-00 rejected")
  end

  def test_is_idempotent_fast_on_long_tokens_and_fails_closed_on_a_slow_pattern
    once = policy.text("mail ana@example.com password=x Bearer abc")

    assert_equal once, policy.text(once)
    Timeout.timeout(5) { assert_equal "a" * 200_000, policy.text("a" * 200_000) }
    assert_equal "[redacted]", policy(patterns: [ /^(a+)+\1$/ ]).text("#{'a' * 40}b")
  end

  def test_structures_hide_the_values_of_sensitive_keys_and_clean_strings
    result = policy.value({ user: { email: "ana@example.com", name: "Ana", password: nil }, list: [ "token=abc", "ok" ], count: 3 })

    assert_equal({ user: { email: "[redacted]", name: "Ana", password: nil }, list: [ "token=[redacted]", "ok" ], count: 3 }, result)
  end

  # ---- reports

  def evidence(**overrides)
    Toolkit::Evidence.new(**{ backend: "prometheus", operation: "latency_p95", filters: { endpoint: "GET /x" }, window: window, query: "up", url: nil }.merge(overrides))
  end

  def leaking_report
    finding = Toolkit::Finding.new(
      analyzer: "explain_exceptions", kind: :exception, claim: "NoMethodError \"Email ana@example.com taken\" raised in A#b (app/a.rb:9).",
      data: {
        exception_class: "NoMethodError", requests_affected: 3, trace_ids: [ "a" * 32 ], top_frame: { path: "app/a.rb", line: 9 },
        code: { lines: [ { number: 9, text: "  boom", highlight: true }, { number: 10, text: %(  API_KEY = "sk-live-abcdef"), highlight: false } ] },
        blame: { author: "Ana Dev", subject: "rotate token=abc123" }, api_token: "abc"
      },
      evidence: [ evidence(filters: { endpoint: "GET /users/ana@example.com" }, query: %(sum(rate(x{path="/r?token=abc"}[1m]))), url: "http://grafana/t?token=abc") ]
    )
    Toolkit::Report.new(analyzer: "explain_exceptions", findings: [ finding ], limits: [ "retry with password=hunter2" ])
  end

  def test_a_report_is_redacted_everywhere_it_carries_text
    redacted = policy.report(leaking_report)

    finding = redacted.findings.first
    json = JSON.generate(redacted.to_h)
    %w[ana@example.com sk-live-abcdef abc123 hunter2 token=abc].each { |secret| refute_includes json, secret, "#{secret} leaked" }
    assert_equal "NoMethodError \"Email [email] taken\" raised in A#b (app/a.rb:9).", finding.claim
    assert_equal "  API_KEY = [redacted]", finding.data[:code][:lines][1][:text]
    assert_equal "[redacted]", finding.data[:api_token]
    assert_equal "GET /users/[email]", finding.evidence.first.filters[:endpoint]
    assert_equal [ "retry with password=[redacted]" ], redacted.limits
  end

  def test_what_is_not_sensitive_survives_a_redacted_report_unchanged
    finding = policy.report(leaking_report).findings.first

    assert_equal [ :exception, "explain_exceptions", "NoMethodError", 3 ], [ finding.kind, finding.analyzer, finding.data[:exception_class], finding.data[:requests_affected] ]
    assert_equal [ "a" * 32 ], finding.data[:trace_ids]
    assert_equal({ path: "app/a.rb", line: 9 }, finding.data[:top_frame])
    assert_equal "Ana Dev", finding.data[:blame][:author]
    assert_equal [ "prometheus", "latency_p95", window ], [ finding.evidence.first.backend, finding.evidence.first.operation, finding.evidence.first.window ]
  end

  def test_redacting_a_report_twice_changes_nothing_more
    once = policy.report(leaking_report)

    assert_equal once.to_h, policy.report(once).to_h
  end

  def test_a_report_with_nothing_sensitive_comes_out_identical
    metrics = FakeAdapters::Metrics.new(latency: [ series(name: "latency_p95", labels: { "endpoint" => "POST /orders" }, values: [ 390, 400, 410 ]) ])
    report = Toolkit::Analyzers::SlowestEndpoints.new(metrics: metrics).call(window: window)

    assert_equal report.to_h, policy.report(report).to_h
  end
end
