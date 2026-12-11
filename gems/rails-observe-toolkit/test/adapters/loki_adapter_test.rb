require "test_helper"

class LokiAdapterTest < Minitest::Test
  Adapter = RailsObserve::Toolkit::Adapters::Loki
  LogQL = RailsObserve::Toolkit::Adapters::LogQL

  class FakeClient
    attr_reader :calls

    def initialize(streams)
      @streams = streams
      @calls = []
    end

    def query_range(**arguments)
      @calls << arguments
      { "status" => "success", "data" => { "resultType" => "streams", "result" => @streams } }
    end
  end

  def line(name, time: "2026-12-10T12:00:01.500000Z", payload: {}, trace_id: "ab" * 16, release: "v1")
    JSON.generate(timestamp: time, name: name, service: "shop", release: release, environment: "test", trace_id: trace_id, span_id: "cd" * 8, payload: payload, tags: {}, context: {})
  end

  def stream(event, *entries, release: "v1")
    { "stream" => { "service" => "shop", "release" => release, "event" => event }, "values" => entries.map { |nanoseconds, text| [ nanoseconds.to_s, text ] } }
  end

  def ns(second)
    (Time.utc(2026, 12, 10, 12, 0, second).to_i * 1_000_000_000).to_s
  end

  def adapter(streams)
    client = FakeClient.new(streams)
    [ Adapter.new(client), client ]
  end

  def search(adapter, **options)
    adapter.search_logs(window: window, service: "shop", **options)
  end

  def test_declares_only_the_logs_capability_and_refuses_the_rest
    adapter, = adapter([])

    assert_equal [ :logs ], Adapter.capabilities
    assert_raises(Toolkit::Unsupported) { adapter.search_traces(window: window) }
    assert_raises(Toolkit::Unsupported) { adapter.list_issues }
  end

  def test_turns_streams_into_log_events_with_the_fields_of_the_gems_events
    adapter, = adapter([ stream("order.placed", [ ns(5), line("order.placed", payload: { "order_id" => 7 }) ]) ])

    event = only(search(adapter))

    assert_equal [ "order.placed", "shop", "v1", "ab" * 16, "cd" * 8 ], [ event.event, event.service, event.release, event.trace_id, event.span_id ]
    assert_equal({ "order_id" => 7 }, event.attributes)
    assert_equal Time.utc(2026, 12, 10, 12, 0, 5), event.time
    assert_equal "info", event.severity
  end

  def test_an_exception_event_and_a_5xx_response_are_errors_and_a_404_is_not
    streams = [
      stream("exception.reported", [ ns(1), line("exception.reported", payload: { "exception_class" => "NoMethodError" }) ]),
      stream("action_controller.request_completed", [ ns(2), line("action_controller.request_completed", payload: { "status" => 500 }) ], [ ns(3), line("action_controller.request_completed", payload: { "status" => 404 }) ])
    ]
    adapter, = adapter(streams)

    severities = search(adapter).to_h { |event| [ event.time.sec, event.severity ] }

    assert_equal({ 1 => "error", 2 => "error", 3 => "info" }, severities)
  end

  def test_events_from_several_streams_are_merged_newest_first_and_limited
    adapter, = adapter([ stream("a", [ ns(1), line("a") ], [ ns(4), line("a") ]), stream("b", [ ns(3), line("b") ], [ ns(2), line("b") ]) ])

    events = search(adapter, limit: 3)

    assert_equal [ 4, 3, 2 ], events.map { |event| event.time.sec }
  end

  def test_a_line_that_is_not_json_is_kept_as_text_with_the_streams_labels
    adapter, = adapter([ stream("legacy", [ ns(1), "plain text line" ]) ])

    event = only(search(adapter))

    assert_equal [ "plain text line", "legacy", "shop", {} ], [ event.body, event.event, event.service, event.attributes ]
  end

  def test_a_json_line_that_is_not_an_object_is_treated_as_text
    adapter, = adapter([ stream("x", [ ns(1), "[1, 2]" ], [ ns(2), "null" ]) ])

    assert_equal 2, search(adapter).size
  end

  def test_a_very_long_line_is_cut
    adapter, = adapter([ stream("x", [ ns(1), "x" * 10_000 ]) ])

    assert_equal 2_000, only(search(adapter)).body.length
  end

  def test_every_event_carries_the_query_that_found_it
    adapter, client = adapter([ stream("a", [ ns(1), line("a") ]) ])

    event = only(search(adapter, event: "a"))

    assert_equal '{service="shop", event="a"}', event.query
    assert_equal event.query, only(client.calls)[:query]
  end

  def test_an_empty_result_is_an_empty_list
    adapter, = adapter([])

    assert_empty search(adapter)
  end

  # ---- LogQL

  def test_the_stream_selector_uses_the_filters_that_were_given
    assert_equal '{service="shop"}', LogQL.events(service: "shop")
    assert_equal '{service="shop", release="v2", event="exception.reported"}', LogQL.events(service: "shop", release: "v2", event: "exception.reported")
  end

  def test_text_and_a_trace_id_add_filters_after_the_selector
    query = LogQL.events(service: "shop", contains: "boom", trace_id: "abc123")

    assert_equal '{service="shop"} |= "boom" | json trace_id="trace_id" | __error__="" | trace_id="abc123"', query
  end

  def test_a_value_cannot_end_its_string_and_add_to_the_query
    query = LogQL.events(service: 'shop"} or {job=~".+', release: 'v1"\\', contains: 'x" |= "y')

    quoted = '"(?:[^"\\\\]|\\\\.)*"'
    structure = /\A\{service=#{quoted}, release=#{quoted}\} \|= #{quoted}\z/
    assert_match structure, query, "each value must stay inside its own string, and nothing else may be added: #{query}"
  end

  def test_bad_arguments_are_refused_before_a_query_is_built
    assert_raises(Toolkit::InvalidQuery) { LogQL.events(service: nil) }
    assert_raises(Toolkit::InvalidQuery) { LogQL.events(service: "") }
    assert_raises(Toolkit::InvalidQuery) { LogQL.events(service: "shop", release: "a\nb") }
    assert_raises(Toolkit::InvalidQuery) { LogQL.events(service: "shop", trace_id: 'abc"} | x') }
    assert_raises(Toolkit::InvalidQuery) { LogQL.events(service: "shop", trace_id: "g" * 5) }
    assert_raises(Toolkit::InvalidQuery) { LogQL.events(service: "shop", contains: "x" * 201) }
  end
end
