require "test_helper"
require "rails_observe/evals"

class EvalsExpectationsTest < Minitest::Test
  E = RailsObserve::Evals::Expectations
  Context = RailsObserve::Evals::Context

  STATEMENT = 'SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = ?'.freeze

  def context(metrics: FakeAdapters::Metrics.new, traces: FakeAdapters::Traces.new)
    Context.new(metrics: metrics, traces: traces, window: window, service: "shop", baseline: "base", release: "rel")
  end

  def latency(endpoint, release, values)
    series(name: "latency_p95", labels: { "endpoint" => endpoint, "release" => release }, values: values)
  end

  def errors(endpoint, release, values)
    series(name: "error_rate", labels: { "endpoint" => endpoint, "release" => release }, values: values, unit: "ratio")
  end

  def deploys
    [ deploy("base", minutes_in: 0), deploy("rel", minutes_in: 30) ]
  end

  def metrics_with(latency: [], error_rate: [])
    FakeAdapters::Metrics.new(deploys: deploys, latency: latency, error_rate: error_rate)
  end

  # ---- DeployComparison

  def test_a_deploy_comparison_passes_when_it_reports_exactly_the_expected_change
    metrics = metrics_with(latency: [ latency("GET /orders", "base", [ 25, 25, 25 ]), latency("GET /orders", "rel", [ 250, 250, 250 ]) ])
    expectation = E::DeployComparison.new(expected: [ [ :latency_regression, "GET /orders" ] ])

    result = expectation.call(context(metrics: metrics), scenario: "n_plus_one")

    assert result.pass?, result.detail
    assert_equal "deploy comparison: exactly latency_regression GET /orders", result.check
    assert_equal 1, result.claims.size
  end

  def test_a_deploy_comparison_fails_on_an_unrelated_finding
    metrics = metrics_with(latency: [
      latency("GET /orders", "base", [ 25, 25, 25 ]), latency("GET /orders", "rel", [ 250, 250, 250 ]),
      latency("GET /products", "base", [ 20, 20, 20 ]), latency("GET /products", "rel", [ 200, 200, 200 ])
    ])
    expectation = E::DeployComparison.new(expected: [ [ :latency_regression, "GET /orders" ] ])

    result = expectation.call(context(metrics: metrics), scenario: "n_plus_one")

    assert result.fail?
    assert_equal "unexpected: latency_regression GET /products", result.detail
  end

  def test_a_deploy_comparison_fails_when_the_expected_change_is_missed
    metrics = metrics_with(latency: [ latency("GET /orders", "base", [ 25, 25, 25 ]), latency("GET /orders", "rel", [ 26, 26, 26 ]) ])
    expectation = E::DeployComparison.new(expected: [ [ :latency_regression, "GET /orders" ] ])

    result = expectation.call(context(metrics: metrics), scenario: "n_plus_one")

    assert result.fail?
    assert_equal "missing: latency_regression GET /orders", result.detail
  end

  def test_an_allowed_side_effect_is_tolerated_but_not_required
    crash = metrics_with(
      error_rate: [ errors("POST /orders", "base", [ 0, 0, 0 ]), errors("POST /orders", "rel", [ 0.2, 0.2, 0.2 ]) ],
      latency: [ latency("POST /orders", "base", [ 40, 40, 40 ]), latency("POST /orders", "rel", [ 100, 100, 100 ]) ]
    )
    crash_without_side_effect = metrics_with(error_rate: [ errors("POST /orders", "base", [ 0, 0, 0 ]), errors("POST /orders", "rel", [ 0.2, 0.2, 0.2 ]) ])
    expectation = E::DeployComparison.new(expected: [ [ :error_rate_increase, "POST /orders" ] ], allowed: [ [ :latency_regression, "POST /orders" ] ])

    assert expectation.call(context(metrics: crash), scenario: "coupon_crash").pass?
    assert expectation.call(context(metrics: crash_without_side_effect), scenario: "coupon_crash").pass?
  end

  def test_something_neither_expected_nor_allowed_still_fails
    metrics = metrics_with(
      error_rate: [ errors("POST /orders", "base", [ 0, 0, 0 ]), errors("POST /orders", "rel", [ 0.2, 0.2, 0.2 ]) ],
      latency: [ latency("GET /products", "base", [ 20, 20, 20 ]), latency("GET /products", "rel", [ 200, 200, 200 ]) ]
    )
    expectation = E::DeployComparison.new(expected: [ [ :error_rate_increase, "POST /orders" ] ], allowed: [ [ :latency_regression, "POST /orders" ] ])

    result = expectation.call(context(metrics: metrics), scenario: "coupon_crash")

    assert result.fail?
    assert_equal "unexpected: latency_regression GET /products", result.detail
  end

  def test_a_required_finding_cannot_be_satisfied_by_an_allowed_one
    metrics = metrics_with(latency: [ latency("POST /orders", "base", [ 40, 40, 40 ]), latency("POST /orders", "rel", [ 100, 100, 100 ]) ])
    expectation = E::DeployComparison.new(expected: [ [ :error_rate_increase, "POST /orders" ] ], allowed: [ [ :latency_regression, "POST /orders" ] ])

    result = expectation.call(context(metrics: metrics), scenario: "coupon_crash")

    assert result.fail?
    assert_equal "missing: error_rate_increase POST /orders", result.detail
  end

  def test_a_deploy_comparison_reports_both_missing_and_unexpected
    metrics = metrics_with(latency: [ latency("GET /products", "base", [ 20, 20, 20 ]), latency("GET /products", "rel", [ 200, 200, 200 ]) ])
    expectation = E::DeployComparison.new(expected: [ [ :latency_regression, "GET /orders" ] ])

    result = expectation.call(context(metrics: metrics), scenario: "n_plus_one")

    assert_equal "missing: latency_regression GET /orders; unexpected: latency_regression GET /products", result.detail
  end

  def test_an_empty_expectation_passes_a_flat_comparison_and_fails_a_noisy_one
    flat = metrics_with(latency: [ latency("GET /orders", "base", [ 25, 25, 25 ]), latency("GET /orders", "rel", [ 26, 24, 25 ]) ])
    noisy = metrics_with(latency: [ latency("GET /orders", "base", [ 25, 25, 25 ]), latency("GET /orders", "rel", [ 250, 250, 250 ]) ])
    expectation = E::DeployComparison.new(expected: [])

    assert expectation.call(context(metrics: flat), scenario: "control").pass?
    assert expectation.call(context(metrics: noisy), scenario: "control").fail?
    assert_equal "deploy comparison: no changes vs baseline", expectation.description
  end

  def test_too_few_samples_make_the_check_inconclusive_not_a_pass
    metrics = metrics_with(latency: [ latency("GET /orders", "base", [ 25, 25, 25 ]), latency("GET /orders", "rel", [ 25 ]) ])

    result = E::DeployComparison.new(expected: []).call(context(metrics: metrics), scenario: "control")

    assert result.inconclusive?
    assert_includes result.detail, "too few"
  end

  def test_a_release_that_was_never_seen_is_inconclusive
    metrics = FakeAdapters::Metrics.new(deploys: [ deploy("base", minutes_in: 0) ])

    result = E::DeployComparison.new(expected: []).call(context(metrics: metrics), scenario: "control")

    assert result.inconclusive?
  end

  # ---- SelfTimeHotspot

  def slow_checkout_trace
    root = span("a1", "POST /orders", from: 0, length: 400, kind: :server)
    tax = span("b1", "tax_calculator.ecommerce", from: 10, length: 350, parent: "a1")
    trace(1, root, tax)
  end

  def test_a_hotspot_expectation_passes_when_the_expected_span_dominates
    expectation = E::SelfTimeHotspot.new(endpoint: "POST /orders", span_name: "tax_calculator", min_share: 0.5)

    result = expectation.call(context(traces: FakeAdapters::Traces.new(traces: [ slow_checkout_trace ])), scenario: "slow_checkout")

    assert result.pass?, result.detail
    assert_includes result.detail, "tax_calculator.ecommerce"
  end

  def test_a_hotspot_expectation_fails_when_a_different_span_dominates
    expectation = E::SelfTimeHotspot.new(endpoint: "POST /orders", span_name: "SELECT products", min_share: 0.5)

    result = expectation.call(context(traces: FakeAdapters::Traces.new(traces: [ slow_checkout_trace ])), scenario: "slow_query")

    assert result.fail?
    assert_includes result.detail, "the top hotspot was tax_calculator.ecommerce"
  end

  def test_a_hotspot_expectation_fails_when_the_share_is_too_small
    expectation = E::SelfTimeHotspot.new(endpoint: "POST /orders", span_name: "tax_calculator", min_share: 0.95)

    result = expectation.call(context(traces: FakeAdapters::Traces.new(traces: [ slow_checkout_trace ])), scenario: "slow_checkout")

    assert result.fail?
    assert_includes result.detail, "below 95%"
  end

  def test_a_hotspot_expectation_is_inconclusive_without_traces
    expectation = E::SelfTimeHotspot.new(endpoint: "POST /orders", span_name: "tax_calculator", min_share: 0.5)

    assert expectation.call(context, scenario: "slow_checkout").inconclusive?
  end

  # ---- RepeatedQuery and NoRepeatedQueries

  def looping_trace(count)
    root = span("a1", "GET /orders", from: 0, length: 300, kind: :server)
    queries = Array.new(count) { |index| span(index + 100, "SELECT order_items", from: index, length: 1, parent: "a1", kind: :client, attributes: { "db.statement" => STATEMENT }) }
    trace(1, root, *queries)
  end

  def test_a_repeated_query_expectation_passes_when_the_statement_loops
    expectation = E::RepeatedQuery.new(endpoint: "GET /orders", statements: [ 'FROM "order_items"' ])

    result = expectation.call(context(traces: FakeAdapters::Traces.new(traces: [ looping_trace(50) ])), scenario: "n_plus_one")

    assert result.pass?, result.detail
  end

  def test_a_repeated_query_expectation_fails_when_a_required_statement_is_missing_or_rare
    expectation = E::RepeatedQuery.new(endpoint: "GET /orders", statements: [ 'FROM "order_items"', 'FROM "products"' ])

    result = expectation.call(context(traces: FakeAdapters::Traces.new(traces: [ looping_trace(50) ])), scenario: "n_plus_one")

    assert result.fail?
    assert_equal 'not repeated at least 20 times: FROM "products"', result.detail
    assert E::RepeatedQuery.new(endpoint: "GET /orders", statements: [ 'FROM "order_items"' ])
      .call(context(traces: FakeAdapters::Traces.new(traces: [ looping_trace(10) ])), scenario: "n_plus_one").fail?
  end

  def test_no_repeated_queries_passes_for_a_healthy_request_and_fails_for_a_loop
    expectation = E::NoRepeatedQueries.new(endpoint: "GET /orders")

    assert expectation.call(context(traces: FakeAdapters::Traces.new(traces: [ looping_trace(3) ])), scenario: "control").pass?
    assert expectation.call(context(traces: FakeAdapters::Traces.new(traces: [ looping_trace(30) ])), scenario: "control").fail?
    assert expectation.call(context, scenario: "control").inconclusive?
  end

  # ---- ExplainsException and NoExceptions

  def failed_request
    json = File.read(File.expand_path("../fixtures/tempo_trace_error.json", __dir__))
    Toolkit::Adapters::OtlpTraceParser.parse(JSON.parse(json))
  end

  def with_checkout(failing_line: "      coupon.percent_off")
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "app/services"))
      lines = (1..60).map { |number| number == 43 ? failing_line : (number == 44 ? "      rate = 10" : "      # line #{number}") }
      File.write(File.join(dir, "app/services/place_order.rb"), lines.join("\n") + "\n")
      yield Toolkit::Source::Checkout.new(root: dir)
    end
  end

  def explains(**overrides)
    options = { endpoint: "POST /orders", exception_class: "NoMethodError", path: "app/services/place_order.rb", label: "discount_percent", code_includes: "percent_off" }
    E::ExplainsException.new(**options.merge(overrides))
  end

  def explain_context(source:, traces: FakeAdapters::Traces.new(traces: [ failed_request ]))
    context(traces: traces).with(source: source)
  end

  def test_an_explain_expectation_passes_when_it_names_the_exception_the_place_and_the_failing_line
    with_checkout do |source|
      result = explains.call(explain_context(source: source), scenario: "coupon_crash")

      assert result.pass?, result.detail
      assert_includes result.detail, "app/services/place_order.rb:43"
    end
  end

  def test_source_code_lines_with_assignments_do_not_trip_the_leaked_literal_check
    with_checkout do |source|
      result = explains.call(explain_context(source: source), scenario: "coupon_crash")

      assert result.pass?, "line 44 of the checkout is `rate = 10`, shown as context: #{result.detail}"
    end
  end

  def test_an_explain_expectation_fails_when_the_exception_place_or_line_is_wrong
    with_checkout do |source|
      assert_includes explains(exception_class: "ArgumentError").call(explain_context(source: source), scenario: "s").detail, "explained NoMethodError, not ArgumentError"
      assert_includes explains(path: "app/models/order.rb").call(explain_context(source: source), scenario: "s").detail, "located it at app/services/place_order.rb"
      assert_includes explains(label: "other_method").call(explain_context(source: source), scenario: "s").detail, "located it in PlaceOrder#discount_percent"
    end
    with_checkout(failing_line: "      coupon&.percent_off") do |source|
      assert explains(code_includes: "coupon.percent_off").call(explain_context(source: source), scenario: "s").fail?
    end
  end

  def test_an_explain_expectation_fails_when_no_code_could_be_shown
    result = explains.call(explain_context(source: nil), scenario: "coupon_crash")

    assert result.fail?
    assert_equal "no source code was shown for the failing line", result.detail
  end

  def test_an_explain_expectation_is_inconclusive_when_there_are_no_failed_requests
    with_checkout do |source|
      result = explains.call(explain_context(source: source, traces: FakeAdapters::Traces.new), scenario: "coupon_crash")

      assert result.inconclusive?
    end
  end

  def test_no_exceptions_passes_on_a_healthy_release_even_though_nothing_was_found_to_examine
    result = E::NoExceptions.new(endpoint: "POST /orders").call(context, scenario: "control")

    assert result.pass?, result.detail
  end

  def test_no_exceptions_fails_when_a_healthy_release_has_failed_requests
    result = E::NoExceptions.new(endpoint: "POST /orders").call(explain_context(source: nil), scenario: "control")

    assert result.fail?
    assert_includes result.detail, "explained 1 exception(s) on a healthy release"
  end

  # ---- hygiene: checks every expectation applies to any report

  class Probe < RailsObserve::Evals::Expectations::Base
    def initialize(report)
      @report = report
    end

    def description
      "probe"
    end

    private
      def run_analyzer(_context)
        @report
      end

      def judge(_report)
        pass
      end
  end

  def report_with(claim: "ok", data: {}, evidence: :default)
    evidence = [ RailsObserve::Toolkit::Evidence.new(backend: "x", operation: "op", filters: {}, window: window, query: "q", url: nil) ] if evidence == :default
    finding = RailsObserve::Toolkit::Finding.new(analyzer: "probe", kind: :k, claim: claim, data: data, evidence: evidence)
    RailsObserve::Toolkit::Report.new(analyzer: "probe", findings: [ finding ], limits: [])
  end

  def test_a_finding_without_evidence_fails_whatever_the_expectation_says
    result = Probe.new(report_with(evidence: [])).call(context, scenario: "s")

    assert result.fail?
    assert_equal "a finding has no evidence", result.detail
  end

  def test_a_sql_literal_in_a_report_fails
    leaking = report_with(data: { statement: 'SELECT * FROM "order_items" WHERE "order_id" = 590' })

    result = Probe.new(leaking).call(context, scenario: "s")

    assert result.fail?
    assert_includes result.detail, "literal"
  end

  def test_an_email_in_a_report_fails
    assert Probe.new(report_with(claim: "ran for ana@example.com")).call(context, scenario: "s").fail?
  end

  def test_a_clean_report_passes
    assert Probe.new(report_with(claim: "p95 rose from 25 ms to 400 ms (16x)", data: { statement: 'SELECT * FROM "t" WHERE "id" = ?' })).call(context, scenario: "s").pass?
  end
end
