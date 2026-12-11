require "test_helper"

class TempoAdapterTest < Minitest::Test
  FIXTURES = File.expand_path("../fixtures", __dir__)

  def window
    Transport::TimeWindow.new(from: Time.at(1_700_000_000), to: Time.at(1_700_003_600))
  end

  def adapter_for(server, **options)
    client = Toolkit::Tempo::Client.build(url: server.url, limits: Transport::Limits.default.with(retry_delay: 0))
    Toolkit::Adapters::Tempo.new(client, **options)
  end

  def search_result
    {
      "traces" => [
        {
          "traceID" => "8f17114c044f6ecc3bd5fd1011a0c5", "rootServiceName" => "ecommerce", "rootTraceName" => "POST /orders",
          "startTimeUnixNano" => "1796930907613297780", "durationMs" => 24, "spanSet" => { "matched" => 1, "spans" => [] }
        },
        { "traceID" => "267c0c209bd43e13750586236584804c", "startTimeUnixNano" => "1796930561146093381" }
      ],
      "metrics" => {}
    }
  end

  def test_it_offers_only_the_traces_capability
    adapter = Toolkit::Adapters::Tempo.new(nil)

    assert adapter.supports?(:traces)
    refute adapter.supports?(:metrics)
    assert_equal [ :traces ], adapter.capabilities
  end

  def test_search_builds_traceql_from_the_filters
    with_server(->(_request) { json_response(search_result) }) do |server|
      adapter_for(server).search_traces(
        window: window, service: "ecommerce", endpoint: "POST /orders", release: "v2", min_duration_ms: 300, errors_only: true, limit: 5
      )

      request = only(server.requests)
      assert_equal "/api/search", request.path
      assert_equal '{ kind = server && resource.service.name = "ecommerce" && name = "POST /orders" && resource.service.version = "v2" && duration > 300000us && status = error }', request.query["q"]
      assert_equal [ "1700000000", "1700003600", "5" ], request.query.values_at("start", "end", "limit")
    end
  end

  def test_search_returns_summaries_with_normalized_ids
    with_server(->(_request) { json_response(search_result) }) do |server|
      summaries = adapter_for(server).search_traces(window: window)

      first, second = summaries
      assert_equal "008f17114c044f6ecc3bd5fd1011a0c5", first.id
      assert_equal [ "ecommerce", "POST /orders", 24, 1 ], [ first.root_service, first.root_name, first.duration_ms, first.matched_spans ]
      assert_equal Time.at(0, 1_796_930_907_613_297_780, :nsec), first.start_time
      assert_equal "267c0c209bd43e13750586236584804c", second.id
      assert_nil second.root_name
      assert_equal 0, second.matched_spans
      assert_equal "8f17114c044f6ecc3bd5fd1011a0c5", first.raw["traceID"]
    end
  end

  def test_search_with_no_traces_returns_an_empty_list
    with_server(->(_request) { json_response({ "traces" => [], "metrics" => {} }) }) do |server|
      assert_equal [], adapter_for(server).search_traces(window: window)
    end
  end

  def test_summaries_link_to_the_ui_when_a_template_is_given
    with_server(->(_request) { json_response(search_result) }) do |server|
      summaries = adapter_for(server, url_template: "https://grafana.example/t/{trace_id}").search_traces(window: window)

      assert_equal "https://grafana.example/t/008f17114c044f6ecc3bd5fd1011a0c5", summaries.first.url
    end
  end

  def test_search_validates_its_input_before_sending
    with_server do |server|
      adapter = adapter_for(server)

      assert_raises(Toolkit::InvalidQuery) { adapter.search_traces(window: window, endpoint: "bad\nname") }
      assert_raises(Toolkit::InvalidQuery) { adapter.search_traces(window: window, min_duration_ms: -1) }
      assert_raises(Toolkit::InvalidQuery) { adapter.search_traces(window: nil) }
      assert_raises(Toolkit::InvalidQuery) { adapter.search_traces(window: window, limit: 0) }

      assert_empty server.requests
    end
  end

  def test_get_trace_returns_the_parsed_trace
    payload = File.read(File.join(FIXTURES, "tempo_trace_error.json"))

    with_server(->(_request) { [ 200, { "Content-Type" => "application/json" }, payload ] }) do |server|
      trace = adapter_for(server).get_trace("267c0c209bd43e13750586236584804c")

      assert_equal "/api/traces/267c0c209bd43e13750586236584804c", only(server.requests).path
      assert_equal 27, trace.spans.size
      assert_equal "267c0c209bd43e13750586236584804c", trace.id
      assert_equal "POST /orders", trace.root.name
    end
  end

  def test_a_trace_found_by_search_and_fetched_has_one_id_in_both_forms
    payload = File.read(File.join(FIXTURES, "tempo_trace_ok.json"))
    search = { "traces" => [ { "traceID" => "1366a83a8b3f7007d03cc7c4ddc5321", "startTimeUnixNano" => "1" } ] }
    handler = ->(request) { request.path == "/api/search" ? json_response(search) : [ 200, {}, payload ] }

    with_server(handler) do |server|
      adapter = adapter_for(server)
      summary = adapter.search_traces(window: window).first
      trace = adapter.get_trace(summary.id)

      assert_equal summary.id, trace.id
      assert_equal "01366a83a8b3f7007d03cc7c4ddc5321", trace.id
    end
  end

  def test_get_trace_raises_not_found_for_an_unknown_trace
    with_server(->(_request) { [ 404, {}, "trace not found" ] }) do |server|
      assert_raises(Transport::NotFound) { adapter_for(server).get_trace("0" * 32) }
    end
  end

  def test_operations_of_other_capabilities_are_unsupported
    adapter = Toolkit::Adapters::Tempo.new(nil)
    window = Transport::TimeWindow.last(60)

    error = assert_raises(Toolkit::Unsupported) { adapter.latency(window: window) }
    assert_equal "tempo does not support latency", error.message
    assert_raises(Toolkit::Unsupported) { adapter.list_deploys(window: window) }
    assert_raises(Toolkit::Unsupported) { adapter.search_logs(window: window, query: "x") }
  end
end
