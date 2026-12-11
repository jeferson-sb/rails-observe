require "test_helper"

class PrometheusAdapterTest < Minitest::Test
  def window
    Transport::TimeWindow.new(from: Time.at(1_700_000_000), to: Time.at(1_700_003_600))
  end

  def matrix(*series)
    json_response({ "status" => "success", "data" => { "resultType" => "matrix", "result" => series } })
  end

  def series(labels, values)
    { "metric" => labels, "values" => values }
  end

  def adapter_for(server)
    client = Toolkit::Prometheus::Client.build(url: server.url, limits: Transport::Limits.default.with(retry_delay: 0))
    Toolkit::Adapters::Prometheus.new(client)
  end

  def sent_expression(server)
    only(server.requests).query["query"]
  end

  def test_it_offers_metrics_and_deploys_but_not_traces
    adapter = Toolkit::Adapters::Prometheus.new(nil)

    assert adapter.supports?(:metrics)
    assert adapter.supports?(:deploys)
    refute adapter.supports?(:traces)
    assert_raises(Toolkit::Unsupported) { adapter.search_traces(window: window) }
    assert_equal "prometheus does not support get_trace", assert_raises(Toolkit::Unsupported) { adapter.get_trace("a") }.message
  end

  def test_latency_asks_for_a_percentile_of_request_durations_grouped_by_endpoint
    with_server(->(_request) { matrix }) do |server|
      adapter_for(server).latency(window: window)

      assert_equal 'histogram_quantile(0.95, sum by (le, span_name) (rate(traces_spanmetrics_latency_bucket{span_kind="SPAN_KIND_SERVER"}[120s])))', sent_expression(server)
    end
  end

  def test_latency_filters_and_groups_as_asked
    with_server(->(_request) { matrix }) do |server|
      adapter_for(server).latency(window: window, step: 30, group_by: [ :endpoint, :release ], percentile: 0.99, service: "shop", endpoint: "POST /orders", release: "v2")

      assert_equal(
        "histogram_quantile(0.99, sum by (le, span_name, service_version) " \
        '(rate(traces_spanmetrics_latency_bucket{span_kind="SPAN_KIND_SERVER", service="shop", span_name="POST /orders", service_version="v2"}[60s])))',
        sent_expression(server)
      )
      assert_equal "30", only(server.requests).query["step"]
    end
  end

  def test_latency_without_grouping_keeps_only_the_le_label
    with_server(->(_request) { matrix }) do |server|
      adapter_for(server).latency(window: window, group_by: [])

      assert_includes sent_expression(server), "sum by (le) "
    end
  end

  def test_latency_returns_series_in_milliseconds_with_toolkit_labels_and_without_nan_points
    body = matrix(
      series({ "span_name" => "POST /orders", "service_version" => "v2" }, [ [ 1_700_000_000, "0.4" ], [ 1_700_000_060, "NaN" ], [ 1_700_000_120, "0.5" ] ]),
      series({ "span_name" => "GET /orders", "service_version" => "v2" }, [ [ 1_700_000_000, "0.02" ] ])
    )

    with_server(->(_request) { body }) do |server|
      result = adapter_for(server).latency(window: window, group_by: [ :endpoint, :release ])

      first = result.first
      assert_equal [ "latency_p95", "ms" ], [ first.name, first.unit ]
      assert_equal({ "endpoint" => "POST /orders", "release" => "v2" }, first.labels)
      assert_equal [ [ Time.at(1_700_000_000), 400.0 ], [ Time.at(1_700_000_120), 500.0 ] ], first.points
      assert_equal 500.0, first.max
      assert_equal 500.0, first.last
      assert_equal sent_expression(server), first.query
      assert_equal 2, result.size
    end
  end

  def test_every_non_finite_value_prometheus_can_send_is_dropped
    body = matrix(series({ "span_name" => "x" }, [ [ 1, "NaN" ], [ 2, "+Inf" ], [ 3, "-Inf" ], [ 4, "Inf" ], [ 5, "2" ] ]))

    with_server(->(_request) { body }) do |server|
      points = adapter_for(server).throughput(window: window).first.points

      assert_equal [ [ Time.at(5), 2.0 ] ], points
    end
  end

  def test_a_series_that_is_entirely_nan_has_no_points_but_is_still_returned
    body = matrix(series({ "span_name" => "idle" }, [ [ 1, "NaN" ], [ 2, "NaN" ] ]))

    with_server(->(_request) { body }) do |server|
      result = adapter_for(server).latency(window: window)

      assert_equal [ [] ], result.map(&:points)
      assert_nil result.first.max
      assert_nil result.first.last
    end
  end

  def test_the_percentile_names_the_series
    with_server(->(_request) { matrix(series({ "span_name" => "x" }, [ [ 1, "1" ] ])) }) do |server|
      assert_equal "latency_p50", adapter_for(server).latency(window: window, percentile: 0.5).first.name
    end
  end

  def test_error_rate_divides_failures_by_all_requests_and_reports_zero_for_groups_without_failures
    with_server(->(_request) { matrix }) do |server|
      adapter_for(server).error_rate(window: window, group_by: [ :endpoint ])

      all = 'sum by (span_name) (rate(traces_spanmetrics_calls_total{span_kind="SPAN_KIND_SERVER"}[120s]))'
      failed = 'sum by (span_name) (rate(traces_spanmetrics_calls_total{span_kind="SPAN_KIND_SERVER", status_code="STATUS_CODE_ERROR"}[120s]))'
      assert_equal "(#{failed} / #{all}) or (0 * #{all})", sent_expression(server)
    end
  end

  def test_error_rate_series_are_ratios
    body = matrix(series({ "span_name" => "POST /orders" }, [ [ 1_700_000_000, "0.25" ] ]))

    with_server(->(_request) { body }) do |server|
      result = adapter_for(server).error_rate(window: window)

      assert_equal [ "error_rate", "ratio", 0.25 ], [ result.first.name, result.first.unit, result.first.last ]
    end
  end

  def test_throughput_is_requests_per_second
    body = matrix(series({ "service_version" => "v1" }, [ [ 1_700_000_000, "3.5" ] ]))

    with_server(->(_request) { body }) do |server|
      result = adapter_for(server).throughput(window: window, group_by: [ :release ])

      assert_equal 'sum by (service_version) (rate(traces_spanmetrics_calls_total{span_kind="SPAN_KIND_SERVER"}[120s]))', sent_expression(server)
      assert_equal [ "throughput", "req/s", { "release" => "v1" }, 3.5 ], [ result.first.name, result.first.unit, result.first.labels, result.first.last ]
    end
  end

  def test_filter_values_cannot_inject_promql
    with_server(->(_request) { matrix }) do |server|
      adapter_for(server).throughput(window: window, endpoint: 'GET /x"} or vector(1) #')

      assert_includes sent_expression(server), 'span_name="GET /x\\"} or vector(1) #"'
    end
  end

  def test_invalid_input_is_refused_before_anything_is_sent
    with_server do |server|
      adapter = adapter_for(server)

      assert_raises(Toolkit::InvalidQuery) { adapter.latency(window: window, percentile: 1) }
      assert_raises(Toolkit::InvalidQuery) { adapter.latency(window: window, percentile: 0) }
      assert_raises(Toolkit::InvalidQuery) { adapter.latency(window: window, percentile: "0.9") }
      assert_raises(Toolkit::InvalidQuery) { adapter.latency(window: window, group_by: [ :job ]) }
      assert_raises(Toolkit::InvalidQuery) { adapter.throughput(window: window, endpoint: "bad\nname") }
      assert_raises(Toolkit::InvalidQuery) { adapter.error_rate(window: window, step: 1) } # 3600 points

      assert_empty server.requests
    end
  end

  def test_list_deploys_finds_the_first_appearance_of_each_release_oldest_first
    body = matrix(
      series({ "service" => "shop", "service_version" => "v2" }, [ [ 1_700_001_800, "5" ], [ 1_700_001_860, "9" ] ]),
      series({ "service" => "shop", "service_version" => "v1" }, [ [ 1_700_000_000, "40" ], [ 1_700_000_060, "44" ] ])
    )

    with_server(->(_request) { body }) do |server|
      deploys = adapter_for(server).list_deploys(window: window)

      assert_equal [ "v1", "v2" ], deploys.map(&:release)
      v1, v2 = deploys
      assert_equal Time.at(1_700_000_000), v1.first_seen_at
      assert v1.before_window
      assert_equal Time.at(1_700_001_800), v2.first_seen_at
      refute v2.before_window
      assert_equal [ "shop", 15 ], [ v2.service, v2.resolution_seconds ]
      assert_equal 'sum by (service, service_version) (traces_spanmetrics_calls_total{span_kind="SPAN_KIND_SERVER", service_version!=""})', sent_expression(server)
    end
  end

  def test_list_deploys_uses_the_finest_step_the_window_allows
    with_server(->(_request) { matrix }) do |server|
      adapter = adapter_for(server)

      adapter.list_deploys(window: Transport::TimeWindow.last(3600))
      adapter.list_deploys(window: Transport::TimeWindow.last(6 * 3600))

      assert_equal [ "15", "24" ], server.requests.map { |request| request.query["step"] }
    end
  end

  def test_list_deploys_can_be_limited_to_one_service
    with_server(->(_request) { matrix }) do |server|
      adapter_for(server).list_deploys(window: window, service: "shop")

      assert_includes sent_expression(server), 'service="shop"'
    end
  end

  def test_list_deploys_with_no_data_is_empty
    with_server(->(_request) { matrix }) do |server|
      assert_equal [], adapter_for(server).list_deploys(window: window)
    end
  end

  def test_a_rejected_query_surfaces_prometheus_own_message
    rejection = json_response({ "status" => "error", "errorType" => "bad_data", "error" => "parse error" }, status: 400)

    with_server(->(_request) { rejection }) do |server|
      assert_raises(Toolkit::QueryRejected) { adapter_for(server).latency(window: window) }
    end
  end
end
