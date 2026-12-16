require "test_helper"

class DeployComparisonTest < Minitest::Test
  Analyzer = Toolkit::Analyzers::DeployComparison

  def latency_for(endpoint, release, values)
    series(name: "latency_p95", labels: { "endpoint" => endpoint, "release" => release }, values: values)
  end

  def errors_for(endpoint, release, values)
    series(name: "error_rate", labels: { "endpoint" => endpoint, "release" => release }, values: values, unit: "ratio")
  end

  def throughput_for(endpoint, release, values)
    series(name: "throughput", labels: { "endpoint" => endpoint, "release" => release }, values: values, unit: "req/s")
  end

  def two_releases
    [ deploy("v1", minutes_in: 0, before_window: true), deploy("v2", minutes_in: 30) ]
  end

  def test_reports_a_latency_regression_with_the_numbers_and_the_deploy_time
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("POST /orders", "v1", [ 25, 26, 24, 25 ]), latency_for("POST /orders", "v2", [ 390, 400, 395, 410 ]) ]
    )

    report = Analyzer.new(metrics: metrics).call(window: window, service: "shop")

    finding = only(report.findings)
    assert_equal :latency_regression, finding.kind
    assert_equal "POST /orders p95 latency rose from 25 ms on v1 to 398 ms on v2 (15.9x), and v2 first appeared at 12:30:00Z.", finding.claim
    assert_equal [ "POST /orders", "v1", "v2", 25.0, 397.5 ], finding.data.values_at(:endpoint, :before_release, :after_release, :before_ms, :after_ms)
    assert_equal [ Time.utc(2026, 12, 10, 12, 30), 15 ], finding.data.values_at(:deployed_at, :deploy_resolution_seconds)
  end

  def test_the_finding_cites_both_series_and_the_deploy_listing
    before = latency_for("POST /orders", "v1", [ 25, 25, 25 ])
    after = latency_for("POST /orders", "v2", [ 400, 400, 400 ])
    metrics = FakeAdapters::Metrics.new(deploys: two_releases, latency: [ before, after ])

    finding = only(Analyzer.new(metrics: metrics).call(window: window).findings)

    assert_equal [ "latency_p95", "latency_p95", "list_deploys" ], finding.evidence.map(&:operation)
    assert_equal [ before.query, after.query, "fake: deploys" ], finding.evidence.map(&:query)
    assert_equal [ "v1", "v2" ], finding.evidence.first(2).map { |evidence| evidence.filters[:release] }
  end

  def test_reports_an_error_rate_increase
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      error_rate: [ errors_for("POST /orders", "v1", [ 0, 0, 0 ]), errors_for("POST /orders", "v2", [ 0.25, 0.3, 0.2 ]) ]
    )

    finding = only(Analyzer.new(metrics: metrics).call(window: window).findings)

    assert_equal :error_rate_increase, finding.kind
    assert_equal "POST /orders error rate rose from 0.0% on v1 to 25.0% on v2.", finding.claim
    assert_equal [ 0.0, 0.25 ], finding.data.values_at(:before_rate, :after_rate)
  end

  def test_reports_an_improvement_too
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("GET /orders", "v1", [ 275, 275, 275 ]), latency_for("GET /orders", "v2", [ 25, 25, 25 ]) ]
    )

    finding = only(Analyzer.new(metrics: metrics).call(window: window).findings)

    assert_equal :latency_improvement, finding.kind
    assert_includes finding.claim, "fell from 275 ms on v1 to 25 ms on v2"
  end

  def test_changes_below_the_thresholds_are_not_reported
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [
        latency_for("GET /small_ratio", "v1", [ 200, 200, 200 ]), latency_for("GET /small_ratio", "v2", [ 250, 250, 250 ]), # 1.25x
        latency_for("GET /small_delta", "v1", [ 4, 4, 4 ]), latency_for("GET /small_delta", "v2", [ 15, 15, 15 ]) # 3.75x but 11 ms
      ]
    )

    assert_empty Analyzer.new(metrics: metrics).call(window: window).findings
  end

  # Found by the eval: p95 sitting on a bucket edge estimated as 53 ms in one release and 32 ms in another, with
  # 91% and 95% of requests under 32 ms. That is rounding, not a change, and must not be reported.
  def test_a_shift_smaller_than_the_bucket_resolution_is_not_reported_in_either_direction
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [
        latency_for("GET /orders", "v1", [ 53, 53, 53 ]), latency_for("GET /orders", "v2", [ 32, 32, 32 ]), # 1.66x down, 21 ms
        latency_for("GET /products", "v1", [ 32, 32, 32 ]), latency_for("GET /products", "v2", [ 60, 60, 60 ]) # 1.9x up, 28 ms
      ]
    )

    assert_empty Analyzer.new(metrics: metrics).call(window: window).findings
  end

  def test_a_shift_of_a_bucket_or_more_is_reported
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("POST /orders", "v1", [ 55, 55, 55 ]), latency_for("POST /orders", "v2", [ 115, 115, 115 ]) ] # 2.09x
    )

    assert_equal [ :latency_regression ], Analyzer.new(metrics: metrics).call(window: window).findings.map(&:kind)
  end

  def test_the_report_says_that_small_latency_changes_are_not_reported
    metrics = FakeAdapters::Metrics.new(deploys: two_releases)

    report = Analyzer.new(metrics: metrics).call(window: window)

    assert(report.limits.any? { |limit| limit.include?("smaller than 2x") })
  end

  def test_thresholds_can_be_tightened
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("GET /small_delta", "v1", [ 4, 4, 4 ]), latency_for("GET /small_delta", "v2", [ 15, 15, 15 ]) ]
    )

    report = Analyzer.new(metrics: metrics).call(window: window, min_delta_ms: 5)

    assert_equal [ :latency_regression ], report.findings.map(&:kind)
  end

  def test_the_median_ignores_one_noisy_step
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("GET /x", "v1", [ 100, 100, 100, 100, 100 ]), latency_for("GET /x", "v2", [ 100, 100, 900, 100, 100 ]) ]
    )

    assert_empty Analyzer.new(metrics: metrics).call(window: window).findings
  end

  # Found by running the toolkit on a second app: two releases of identical code, an endpoint with about 3 requests per
  # 15-second step, and the per-step p95 of those few requests swung from 154 ms to 62 ms.
  def test_an_endpoint_with_too_little_traffic_is_not_compared_and_the_report_says_why
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("GET /rss", "v1", [ 154, 150, 160 ]), latency_for("GET /rss", "v2", [ 62, 60, 64 ]) ],
      throughput: [ throughput_for("GET /rss", "v1", [ 0.2, 0.2, 0.2 ]), throughput_for("GET /rss", "v2", [ 0.2, 0.2, 0.2 ]) ] # 3 requests a step
    )

    report = Analyzer.new(metrics: metrics).call(window: window)

    assert_empty report.findings
    assert_includes report.limits.join("\n"), "GET /rss: too little traffic to compare (about 3 requests per 15 s step on v1 and 3 on v2; at least 10 are needed)"
  end

  def test_one_quiet_release_is_enough_to_skip_the_comparison
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("GET /x", "v1", [ 25, 25, 25 ]), latency_for("GET /x", "v2", [ 400, 400, 400 ]) ],
      throughput: [ throughput_for("GET /x", "v1", [ 5, 5, 5 ]), throughput_for("GET /x", "v2", [ 0.1, 0.1, 0.1 ]) ]
    )

    report = Analyzer.new(metrics: metrics).call(window: window)

    assert_empty report.findings
    assert_includes report.limits.join("\n"), "about 75 requests per 15 s step on v1 and 1.5 on v2"
  end

  def test_an_endpoint_with_enough_traffic_is_still_reported_and_cites_its_volume
    throughput_before = throughput_for("POST /orders", "v1", [ 2, 2, 2 ])
    throughput_after = throughput_for("POST /orders", "v2", [ 2, 2, 2 ])
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("POST /orders", "v1", [ 25, 25, 25 ]), latency_for("POST /orders", "v2", [ 400, 400, 400 ]) ],
      throughput: [ throughput_before, throughput_after ]
    )

    finding = only(Analyzer.new(metrics: metrics).call(window: window).findings)

    assert_equal :latency_regression, finding.kind
    assert_equal [ 30.0, 30.0 ], finding.data.values_at(:before_requests_per_step, :after_requests_per_step)
    assert_equal [ "latency_p95", "latency_p95", "throughput", "throughput", "list_deploys" ], finding.evidence.map(&:operation)
  end

  def test_idle_steps_outside_the_time_a_release_served_do_not_count_against_an_endpoint
    busy_then_idle = [ 2, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0 ] # served 30 requests a step for three steps, then nothing
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("POST /orders", "v1", [ 25, 25, 25 ]), latency_for("POST /orders", "v2", [ 400, 400, 400 ]) ],
      throughput: [ throughput_for("POST /orders", "v1", busy_then_idle), throughput_for("POST /orders", "v2", busy_then_idle) ]
    )

    finding = only(Analyzer.new(metrics: metrics).call(window: window).findings)

    assert_equal [ 30.0, 30.0 ], finding.data.values_at(:before_requests_per_step, :after_requests_per_step)
  end

  def test_an_error_rate_over_a_handful_of_requests_is_not_reported
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      error_rate: [ errors_for("GET /rss", "v1", [ 0, 0, 0 ]), errors_for("GET /rss", "v2", [ 0.33, 0, 0.33 ]) ], # one failure in three requests
      throughput: [ throughput_for("GET /rss", "v1", [ 0.2, 0.2, 0.2 ]), throughput_for("GET /rss", "v2", [ 0.2, 0.2, 0.2 ]) ]
    )

    report = Analyzer.new(metrics: metrics).call(window: window)

    assert_empty report.findings
    assert_includes report.limits.join("\n"), "GET /rss: too little traffic to compare"
  end

  def test_when_the_backend_gives_no_request_volume_the_comparison_goes_ahead
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("POST /orders", "v1", [ 25, 25, 25 ]), latency_for("POST /orders", "v2", [ 400, 400, 400 ]) ]
    )

    finding = only(Analyzer.new(metrics: metrics).call(window: window).findings)

    assert_equal :latency_regression, finding.kind
    assert_nil finding.data[:before_requests_per_step]
  end

  def test_the_traffic_threshold_can_be_lowered
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("GET /rss", "v1", [ 154, 150, 160 ]), latency_for("GET /rss", "v2", [ 400, 400, 400 ]) ],
      throughput: [ throughput_for("GET /rss", "v1", [ 0.2, 0.2, 0.2 ]), throughput_for("GET /rss", "v2", [ 0.2, 0.2, 0.2 ]) ]
    )

    report = Analyzer.new(metrics: metrics).call(window: window, min_requests_per_step: 2)

    assert_equal [ :latency_regression ], report.findings.map(&:kind)
  end

  def test_too_few_samples_are_reported_instead_of_compared
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [ latency_for("GET /x", "v1", [ 25, 25, 25 ]), latency_for("GET /x", "v2", [ 400, 400 ]) ]
    )

    report = Analyzer.new(metrics: metrics).call(window: window)

    assert_empty report.findings
    assert_includes report.limits, "GET /x: too few latency samples to compare (need 3 per release)."
  end

  def test_findings_are_ordered_failures_then_slowdowns_then_improvements_and_by_size_within_a_kind
    metrics = FakeAdapters::Metrics.new(
      deploys: two_releases,
      latency: [
        latency_for("GET /better", "v1", [ 300, 300, 300 ]), latency_for("GET /better", "v2", [ 30, 30, 30 ]),
        latency_for("GET /slow", "v1", [ 50, 50, 50 ]), latency_for("GET /slow", "v2", [ 200, 200, 200 ]),
        latency_for("GET /slower", "v1", [ 50, 50, 50 ]), latency_for("GET /slower", "v2", [ 900, 900, 900 ])
      ],
      error_rate: [ errors_for("GET /broken", "v1", [ 0, 0, 0 ]), errors_for("GET /broken", "v2", [ 0.5, 0.5, 0.5 ]) ]
    )

    findings = Analyzer.new(metrics: metrics).call(window: window).findings

    assert_equal [ [ :error_rate_increase, "GET /broken" ], [ :latency_regression, "GET /slower" ], [ :latency_regression, "GET /slow" ], [ :latency_improvement, "GET /better" ] ],
      findings.map { |finding| [ finding.kind, finding.data[:endpoint] ] }
  end

  def test_an_endpoint_seen_in_only_one_release_is_not_compared
    metrics = FakeAdapters::Metrics.new(deploys: two_releases, latency: [ latency_for("GET /new", "v2", [ 900, 900, 900 ]) ])

    assert_empty Analyzer.new(metrics: metrics).call(window: window).findings
  end

  def test_compares_the_two_newest_releases_by_default
    deploys = [ deploy("v1", minutes_in: 0), deploy("v2", minutes_in: 20), deploy("v3", minutes_in: 40) ]
    metrics = FakeAdapters::Metrics.new(
      deploys: deploys,
      latency: [ latency_for("GET /x", "v1", [ 10, 10, 10 ]), latency_for("GET /x", "v2", [ 100, 100, 100 ]), latency_for("GET /x", "v3", [ 100, 100, 100 ]) ]
    )

    report = Analyzer.new(metrics: metrics).call(window: window)

    assert_empty report.findings # v2 vs v3 is flat; v1 is not involved
  end

  def test_releases_can_be_chosen_explicitly
    deploys = [ deploy("v1", minutes_in: 0), deploy("v2", minutes_in: 20), deploy("v3", minutes_in: 40) ]
    metrics = FakeAdapters::Metrics.new(
      deploys: deploys,
      latency: [ latency_for("GET /x", "v1", [ 10, 10, 10 ]), latency_for("GET /x", "v3", [ 100, 100, 100 ]) ]
    )

    finding = only(Analyzer.new(metrics: metrics).call(window: window, before: "v1", after: "v3").findings)

    assert_equal [ "v1", "v3" ], finding.data.values_at(:before_release, :after_release)
  end

  def test_a_single_release_has_nothing_to_compare
    metrics = FakeAdapters::Metrics.new(deploys: [ deploy("v1", minutes_in: 0) ])

    report = Analyzer.new(metrics: metrics).call(window: window)

    assert_empty report.findings
    assert_equal [ "Only one release (v1) was seen in the window, so there is nothing to compare it with." ], report.limits
  end

  def test_no_releases_at_all_is_reported
    report = Analyzer.new(metrics: FakeAdapters::Metrics.new).call(window: window)

    assert_equal [ "No releases were seen serving requests in the window." ], report.limits
  end

  def test_a_named_release_that_was_not_seen_is_reported
    metrics = FakeAdapters::Metrics.new(deploys: two_releases)

    report = Analyzer.new(metrics: metrics).call(window: window, after: "v9")

    assert_empty report.findings
    assert_includes report.limits.first, "v9"
    assert_includes report.limits.first, "[\"v1\", \"v2\"]"
  end

  def test_limits_mention_a_release_that_was_already_running_and_the_time_resolution
    metrics = FakeAdapters::Metrics.new(deploys: [ deploy("v1", minutes_in: 0, before_window: true), deploy("v2", minutes_in: 30, before_window: true) ])

    report = Analyzer.new(metrics: metrics).call(window: window)

    assert_includes report.limits, "v2 was already running when the window began, so its start is earlier than shown."
    assert_includes report.limits, "Release times are as precise as 15 seconds (the query step)."
  end

  def test_asks_for_series_per_endpoint_and_release
    metrics = FakeAdapters::Metrics.new(deploys: two_releases)

    Analyzer.new(metrics: metrics).call(window: window, service: "shop", endpoint: "POST /orders")

    latency_call = metrics.calls.find { |operation, _| operation == :latency }.last
    assert_equal [ [ :endpoint, :release ], "shop", "POST /orders" ], latency_call.values_at(:group_by, :service, :endpoint)
  end

  def test_the_default_step_is_the_finest_the_window_allows
    metrics = FakeAdapters::Metrics.new(deploys: two_releases)
    hour = Transport::TimeWindow.new(from: FakeAdapters::T0, to: FakeAdapters::T0 + 3600)
    six_hours = Transport::TimeWindow.new(from: FakeAdapters::T0, to: FakeAdapters::T0 + (6 * 3600))

    Analyzer.new(metrics: metrics).call(window: hour)
    Analyzer.new(metrics: metrics).call(window: six_hours)
    Analyzer.new(metrics: metrics).call(window: hour, step: 120)

    steps = metrics.calls.select { |operation, _| operation == :latency }.map { |_, arguments| arguments[:step] }
    assert_equal [ 15, 24, 120 ], steps
  end

  def test_it_needs_metrics_and_deploys
    assert_raises(Toolkit::Unsupported) { Analyzer.new(metrics: FakeAdapters::Traces.new) }
  end
end
