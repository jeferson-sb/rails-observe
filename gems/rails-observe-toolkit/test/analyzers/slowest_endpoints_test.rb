require "test_helper"

class SlowestEndpointsTest < Minitest::Test
  Analyzer = Toolkit::Analyzers::SlowestEndpoints

  def latency_for(endpoint, values)
    series(name: "latency_p95", labels: { "endpoint" => endpoint }, values: values)
  end

  def test_ranks_by_the_typical_p95_not_by_the_single_worst_step
    spiky = latency_for("GET /spiky", [ 100, 100, 100, 900 ])
    steady = latency_for("GET /steady", [ 200, 200, 200, 200 ])
    metrics = FakeAdapters::Metrics.new(latency: [ spiky, steady ])

    report = Analyzer.new(metrics: metrics).call(window: window)

    assert_equal [ "GET /steady", "GET /spiky" ], report.findings.map { |finding| finding.data[:endpoint] }
    assert_equal [ 1, 2 ], report.findings.map { |finding| finding.data[:rank] }
    spiky_finding = report.findings.last
    assert_equal [ 100.0, 900.0 ], [ spiky_finding.data[:typical_ms], spiky_finding.data[:worst_ms] ]
  end

  def test_each_finding_states_the_numbers_and_cites_every_series_it_used
    latency = latency_for("POST /orders", [ 380, 400, 420 ])
    throughput = series(name: "throughput", labels: { "endpoint" => "POST /orders" }, values: [ 2, 2, 3 ], unit: "req/s")
    errors = series(name: "error_rate", labels: { "endpoint" => "POST /orders" }, values: [ 0.2, 0.3, 0.25 ], unit: "ratio")
    metrics = FakeAdapters::Metrics.new(latency: [ latency ], throughput: [ throughput ], error_rate: [ errors ])

    finding = Analyzer.new(metrics: metrics).call(window: window, service: "shop").findings.then { |findings| only(findings) }

    assert_equal :slow_endpoint, finding.kind
    assert_equal "POST /orders is #1 slowest: typical p95 400 ms (worst 420 ms), 2.333 requests/s, 25.0% errors.", finding.claim
    assert_equal [ "latency_p95", "throughput", "error_rate" ], finding.evidence.map(&:operation)
    assert_equal [ latency.query, throughput.query, errors.query ], finding.evidence.map(&:query)
    assert_equal({ service: "shop", endpoint: "POST /orders" }, finding.evidence.first.filters)
    assert_equal [ "metrics" ], finding.evidence.map(&:backend).uniq
  end

  def test_asks_the_adapter_for_per_endpoint_series_with_the_given_filters
    metrics = FakeAdapters::Metrics.new

    Analyzer.new(metrics: metrics).call(window: window, service: "shop", release: "v2", percentile: 0.99, step: 30)

    operation, arguments = metrics.calls.first
    assert_equal :latency, operation
    assert_equal [ [ :endpoint ], "shop", "v2", 0.99, 30 ], arguments.values_at(:group_by, :service, :release, :percentile, :step)
    assert_equal [ :latency, :throughput, :error_rate ], metrics.calls.map(&:first)
  end

  def test_the_limit_caps_how_many_endpoints_are_reported
    all = (1..5).map { |number| latency_for("GET /e#{number}", [ number * 10 ] * 3) }

    report = Analyzer.new(metrics: FakeAdapters::Metrics.new(latency: all)).call(window: window, limit: 2)

    assert_equal [ "GET /e5", "GET /e4" ], report.findings.map { |finding| finding.data[:endpoint] }
  end

  def test_endpoints_without_throughput_or_errors_are_still_reported_without_those_numbers
    metrics = FakeAdapters::Metrics.new(latency: [ latency_for("GET /x", [ 50, 50 ]) ])

    finding = Analyzer.new(metrics: metrics).call(window: window).findings.then { |findings| only(findings) }

    assert_equal "GET /x is #1 slowest: typical p95 50 ms (worst 50 ms).", finding.claim
    assert_nil finding.data[:requests_per_second]
    assert_equal 1, finding.evidence.size
  end

  def test_an_endpoint_with_no_samples_is_left_out_and_the_report_says_so
    metrics = FakeAdapters::Metrics.new(latency: [ latency_for("GET /idle", []), latency_for("GET /busy", [ 10, 10 ]) ])

    report = Analyzer.new(metrics: metrics).call(window: window)

    assert_equal [ "GET /busy" ], report.findings.map { |finding| finding.data[:endpoint] }
    assert_includes report.limits, "Endpoints with no samples in the window are not listed."
  end

  def test_no_data_is_reported_as_no_data_not_as_all_fine
    report = Analyzer.new(metrics: FakeAdapters::Metrics.new).call(window: window)

    assert_empty report.findings
    assert_includes report.limits, "No request metrics were found in the window."
  end

  def test_it_needs_an_adapter_with_the_metrics_capability
    error = assert_raises(Toolkit::Unsupported) { Analyzer.new(metrics: FakeAdapters::Traces.new) }

    assert_includes error.message, "metrics"
  end

  def test_the_report_serializes_to_json
    metrics = FakeAdapters::Metrics.new(latency: [ latency_for("GET /x", [ 50, 60 ]) ])

    report = Analyzer.new(metrics: metrics).call(window: window)
    parsed = JSON.parse(JSON.generate(report.to_h))

    assert_equal "slowest_endpoints", parsed["analyzer"]
    assert_equal "slow_endpoint", parsed["findings"].first["kind"]
    assert_equal "2026-12-10T12:00:00Z", parsed["findings"].first["evidence"].first["window"]["from"]
  end
end
