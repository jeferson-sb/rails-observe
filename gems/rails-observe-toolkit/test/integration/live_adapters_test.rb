require "test_helper"

# The adapters against the example stack's real Tempo and Prometheus. The release history these
# check (v1-aaaa111 healthy, then v2-bbbb222 with slow_checkout and coupon_crash) comes from the
# "Simulating a deploy" section of the example app's README; tests that need it skip without it.
class LiveAdaptersTest < Minitest::Test
  V1 = "v1-aaaa111".freeze
  V2 = "v2-bbbb222".freeze

  def setup
    tempo_url = ENV["TEMPO_URL"]
    prometheus_url = ENV["PROMETHEUS_URL"]
    skip "set TEMPO_URL and PROMETHEUS_URL to run the integration tests" unless tempo_url && prometheus_url

    @tempo = Toolkit::Adapters::Tempo.new(Toolkit::Tempo::Client.build(url: tempo_url))
    @prometheus = Toolkit::Adapters::Prometheus.new(Toolkit::Prometheus::Client.build(url: prometheus_url))
    @window = Transport::TimeWindow.last(6 * 3600)
  end

  def releases_seen
    @releases_seen ||= @prometheus.list_deploys(window: @window).map(&:release)
  end

  def require_release_history
    skip "needs the #{V1} / #{V2} history from the example app README" unless (releases_seen & [ V1, V2 ]).size == 2
  end

  def test_search_returns_normalized_summaries
    summaries = @tempo.search_traces(window: @window, service: "ecommerce", endpoint: "POST /orders", limit: 5)
    skip "no POST /orders traces in the last 6 hours; run bin/traffic in the example app" if summaries.empty?

    assert(summaries.all? { |summary| summary.id.match?(/\A\h{32}\z/) })
    assert(summaries.all? { |summary| summary.root_name == "POST /orders" && summary.root_service == "ecommerce" })
  end

  def test_a_trace_has_the_same_id_whether_it_came_from_search_or_from_the_trace_itself
    summary = @tempo.search_traces(window: @window, service: "ecommerce", limit: 20).find { |candidate| candidate.id.start_with?("0") }
    summary ||= @tempo.search_traces(window: @window, service: "ecommerce", limit: 1).first
    skip "no traces in the last 6 hours" unless summary

    trace = @tempo.get_trace(summary.id, window: @window)

    assert_equal summary.id, trace.id
    assert_equal summary.root_name, trace.root.name
  end

  def test_a_fetched_trace_has_a_consistent_span_tree
    summary = @tempo.search_traces(window: @window, service: "ecommerce", release: V2, limit: 1).first
    skip "no #{V2} traces in the last 6 hours" unless summary

    trace = @tempo.get_trace(summary.id, window: @window)
    ids = trace.spans.map(&:id)

    assert_equal V2, trace.root.release
    assert_equal :server, trace.root.kind
    assert(trace.spans.all? { |span| span.root? || ids.include?(span.parent_id) })
    assert_equal ids.uniq, ids
  end

  def test_errors_only_returns_traces_whose_request_failed
    failed = @tempo.search_traces(window: @window, service: "ecommerce", release: V2, errors_only: true, limit: 3)
    skip "no failed #{V2} requests in the last 6 hours" if failed.empty?

    failed.each do |summary|
      trace = @tempo.get_trace(summary.id, window: @window)

      assert trace.root.error?, "expected #{summary.id} to have a failed request span"
      assert_equal "NoMethodError", trace.root.events.find { |event| event.name == "exception" }.attributes["exception.type"]
    end
  end

  def test_min_duration_only_returns_slow_requests
    slow = @tempo.search_traces(window: @window, service: "ecommerce", endpoint: "POST /orders", min_duration_ms: 300, limit: 5)
    skip "no requests over 300 ms in the last 6 hours" if slow.empty?

    assert(slow.all? { |summary| summary.duration_ms >= 300 })
  end

  def test_latency_by_release_shows_the_regression
    require_release_history

    series = @prometheus.latency(window: @window, group_by: [ :release ], endpoint: "POST /orders", service: "ecommerce")
    by_release = series.to_h { |one| [ one.labels["release"], one ] }

    assert_operator by_release.fetch(V2).max, :>, by_release.fetch(V1).max * 3
    assert_equal "ms", by_release.fetch(V2).unit
  end

  def test_error_rate_by_release_is_zero_before_and_positive_after
    require_release_history

    series = @prometheus.error_rate(window: @window, group_by: [ :release ], endpoint: "POST /orders", service: "ecommerce")
    by_release = series.to_h { |one| [ one.labels["release"], one ] }

    assert_equal 0.0, by_release.fetch(V1).max
    assert_operator by_release.fetch(V2).max, :>, 0.05
    assert_operator by_release.fetch(V2).max, :<=, 1.0
  end

  def test_throughput_is_positive_for_every_endpoint_that_served_requests
    series = @prometheus.throughput(window: @window, service: "ecommerce")
    skip "no requests in the last 6 hours" if series.empty?

    assert(series.all? { |one| one.points.any? && one.max >= 0 })
    assert_includes series.map { |one| one.labels["endpoint"] }, "POST /orders"
  end

  def test_deploys_list_both_releases_oldest_first
    require_release_history

    deploys = @prometheus.list_deploys(window: @window, service: "ecommerce")
    releases = deploys.map(&:release)

    assert_operator releases.index(V1), :<, releases.index(V2)
    assert_operator deploys.find { |deploy| deploy.release == V1 }.first_seen_at, :<, deploys.find { |deploy| deploy.release == V2 }.first_seen_at
    assert(deploys.all? { |deploy| deploy.service == "ecommerce" })
  end

  def test_a_failed_request_trace_is_in_the_release_the_deploy_list_says
    require_release_history

    summary = @tempo.search_traces(window: @window, release: V2, errors_only: true, limit: 1).first
    skip "no failed #{V2} requests in the last 6 hours" unless summary
    v2_first_seen = @prometheus.list_deploys(window: @window).find { |deploy| deploy.release == V2 }.first_seen_at

    assert_operator summary.start_time, :>=, v2_first_seen - 120
  end
end
