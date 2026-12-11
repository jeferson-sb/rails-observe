require "test_helper"

class QuotingTest < Minitest::Test
  Quoting = RailsObserve::Toolkit::Adapters::Quoting

  def test_wraps_a_value_in_double_quotes
    assert_equal '"GET /orders"', Quoting.string("GET /orders")
  end

  def test_escapes_quotes_and_backslashes_so_a_value_cannot_end_its_string
    assert_equal '"say \\"hi\\""', Quoting.string('say "hi"')
    assert_equal '"a\\\\b"', Quoting.string('a\\b')
    assert_equal '"x\\"} or vector(1) #"', Quoting.string('x"} or vector(1) #')
  end

  def test_a_backslash_before_a_quote_is_escaped_in_the_right_order
    assert_equal '"\\\\\\""', Quoting.string('\\"')
  end

  def test_refuses_values_that_are_not_plain_non_empty_short_strings
    [ nil, 42, :sym, "", "a" * 201, "line\nbreak", "tab\there", "nul\0byte" ].each do |bad|
      assert_raises(Toolkit::InvalidQuery, "expected #{bad.inspect} to be refused") { Quoting.string(bad) }
    end
  end

  def test_the_error_names_what_was_wrong
    error = assert_raises(Toolkit::InvalidQuery) { Quoting.string("", what: "endpoint") }

    assert_includes error.message, "endpoint"
  end
end

class TraceQLTest < Minitest::Test
  TraceQL = RailsObserve::Toolkit::Adapters::TraceQL

  def test_with_no_filters_it_selects_server_spans
    assert_equal "{ kind = server }", TraceQL.request_spans
  end

  def test_combines_every_filter_with_and
    query = TraceQL.request_spans(service: "shop", endpoint: "POST /orders", release: "v2", min_duration_ms: 300, errors_only: true)

    assert_equal '{ kind = server && resource.service.name = "shop" && name = "POST /orders" && resource.service.version = "v2" && duration > 300000us && status = error }', query
  end

  def test_fractional_durations_keep_their_precision
    assert_equal "{ kind = server && duration > 1500us }", TraceQL.request_spans(min_duration_ms: 1.5)
  end

  def test_values_cannot_break_out_of_their_string
    query = TraceQL.request_spans(endpoint: 'x" || true || name = "')

    assert_equal '{ kind = server && name = "x\\" || true || name = \\"" }', query
  end

  def test_refuses_durations_that_are_not_positive_numbers
    [ 0, -5, "300", nil, Float::NAN, Float::INFINITY ].each do |bad|
      next if bad.nil?

      assert_raises(Toolkit::InvalidQuery, "expected #{bad.inspect} to be refused") { TraceQL.request_spans(min_duration_ms: bad) }
    end
  end
end

class PromQLTest < Minitest::Test
  PromQL = RailsObserve::Toolkit::Adapters::PromQL

  def test_the_selector_always_restricts_to_server_spans
    assert_equal '{span_kind="SPAN_KIND_SERVER"}', PromQL.selector
  end

  def test_the_selector_adds_filters_with_escaping
    selector = PromQL.selector(service: "shop", endpoint: 'GET /a"b', release: "v1", extra: [ 'status_code="STATUS_CODE_ERROR"' ])

    assert_equal '{span_kind="SPAN_KIND_SERVER", status_code="STATUS_CODE_ERROR", service="shop", span_name="GET /a\\"b", service_version="v1"}', selector
  end

  def test_group_names_map_to_prometheus_labels
    assert_equal [ "span_name", "service_version" ], PromQL.labels_for([ :endpoint, :release ])
    assert_equal [ "span_name" ], PromQL.labels_for([ :endpoint, :endpoint ])
    assert_equal [], PromQL.labels_for([])
    assert_equal [], PromQL.labels_for(nil)
  end

  def test_refuses_to_group_by_anything_else
    [ :span_name, :__name__, "endpoint", :job ].each do |bad|
      assert_raises(Toolkit::InvalidQuery, "expected #{bad.inspect} to be refused") { PromQL.labels_for([ bad ]) }
    end
  end

  def test_by_clause
    assert_equal "", PromQL.by_clause([])
    assert_equal " by (span_name, service)", PromQL.by_clause([ "span_name", "service" ])
  end

  def test_rate_range_is_twice_the_step_but_never_below_a_minute
    assert_equal "60s", PromQL.rate_range(15)
    assert_equal "120s", PromQL.rate_range(60)
    assert_equal "600s", PromQL.rate_range(300)
  end
end
