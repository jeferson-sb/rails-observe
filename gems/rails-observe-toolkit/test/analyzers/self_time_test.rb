require "test_helper"

class SelfTimeTest < Minitest::Test
  Analyzer = Toolkit::Analyzers::SelfTime

  def self_time(trace, span)
    Analyzer.self_time_ms(trace, span)
  end

  def test_a_span_without_children_is_all_self_time
    only_span = span(1, "root", from: 0, length: 100)

    assert_in_delta 100, self_time(trace(1, only_span), only_span), 0.01
  end

  def test_self_time_excludes_the_time_covered_by_children
    parent = span(1, "parent", from: 0, length: 100)
    child = span(2, "child", from: 10, length: 30, parent: 1)

    assert_in_delta 70, self_time(trace(1, parent, child), parent), 0.01
  end

  def test_overlapping_children_are_counted_once
    parent = span(1, "parent", from: 0, length: 100)
    first = span(2, "a", from: 10, length: 30, parent: 1) # 10..40
    second = span(3, "b", from: 30, length: 40, parent: 1) # 30..70, overlaps a: covered 10..70 = 60

    assert_in_delta 40, self_time(trace(1, parent, first, second), parent), 0.01
  end

  def test_children_that_run_past_the_parent_are_clipped
    parent = span(1, "parent", from: 0, length: 100)
    late = span(2, "late", from: 80, length: 50, parent: 1) # 80..130, only 80..100 is inside

    assert_in_delta 80, self_time(trace(1, parent, late), parent), 0.01
  end

  def test_a_child_entirely_outside_the_parent_covers_nothing
    parent = span(1, "parent", from: 0, length: 100)
    stray = span(2, "stray", from: 150, length: 20, parent: 1)

    assert_in_delta 100, self_time(trace(1, parent, stray), parent), 0.01
  end

  def test_self_time_is_never_negative
    parent = span(1, "parent", from: 0, length: 10)
    child = span(2, "child", from: 0, length: 10, parent: 1)

    assert_in_delta 0, self_time(trace(1, parent, child), parent), 0.01
  end

  def slow_checkout_trace(id = 1)
    root = span("a#{id}", "POST /orders", from: 0, length: 405, kind: :server)
    tax = span("b#{id}", "tax_calculator", from: 20, length: 355, parent: "a#{id}")
    query = span("c#{id}", "SELECT products", from: 1, length: 5, parent: "a#{id}", kind: :client, attributes: { "db.statement" => "SELECT * FROM products" })
    trace(id, root, tax, query)
  end

  def test_finds_where_a_slow_request_spends_its_time
    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(slow_checkout_trace)

    names = report.findings.map { |finding| finding.data[:span_name] }
    assert_equal [ "tax_calculator", "POST /orders" ], names # 355 ms (87.7%) then the root's own 45 ms (11.1%)
    top = report.findings.first
    assert_equal :self_time_hotspot, top.kind
    assert_in_delta 0.8765, top.data[:share], 0.001
    assert_equal 355.0, top.data[:self_ms_per_request]
    assert_match(/\AIn trace 0+1 \(POST \/orders, 405 ms\), 87\.7% of the time \(355 ms per request\) is spent in tax_calculator itself/, top.claim)
  end

  def test_spans_below_the_minimum_share_are_not_reported
    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(slow_checkout_trace, min_share: 0.5)

    assert_equal [ "tax_calculator" ], report.findings.map { |finding| finding.data[:span_name] }
  end

  def test_the_limit_caps_the_number_of_hotspots
    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(slow_checkout_trace, limit: 1)

    assert_equal 1, report.findings.size
  end

  def test_spans_with_the_same_name_are_added_together
    root = span(1, "GET /orders", from: 0, length: 100, kind: :server)
    queries = (2..5).map { |id| span(id, "SELECT orders", from: (id - 2) * 20, length: 20, parent: 1, kind: :client, attributes: { "db.statement" => "SELECT * FROM orders" }) }

    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(trace(1, root, *queries))

    finding = report.findings.first
    assert_equal "SELECT orders", finding.data[:span_name]
    assert_equal [ 80.0, 4.0, "SELECT * FROM orders" ], finding.data.values_at(:self_ms_per_request, :calls_per_request, :sample_statement)
  end

  def test_a_sql_hotspot_shows_the_shape_of_the_query_not_its_values
    root = span(1, "GET /users", from: 0, length: 100, kind: :server)
    query = span(2, "SELECT users", from: 0, length: 90, parent: 1, kind: :client, attributes: { "db.statement" => %(SELECT * FROM "users" WHERE "email" = 'ana@example.com') })

    finding = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(trace(1, root, query)).findings.first

    assert_equal 'SELECT * FROM "users" WHERE "email" = ?', finding.data[:sample_statement]
    refute_includes JSON.generate(finding.to_h), "ana@example.com"
  end

  def test_the_finding_cites_the_trace_it_read
    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(slow_checkout_trace)

    evidence = only(report.findings.first.evidence)
    assert_equal [ "get_trace", { trace_id: "0" * 31 + "1" } ], [ evidence.operation, evidence.filters ]
  end

  def test_for_endpoint_samples_traces_and_averages_across_them
    adapter = FakeAdapters::Traces.new(traces: [ slow_checkout_trace(1), slow_checkout_trace(2) ])

    report = Analyzer.new(traces: adapter).for_endpoint(window: window, endpoint: "POST /orders", service: "shop", release: "v2", min_duration_ms: 300, sample: 5)

    finding = report.findings.first
    assert_equal "tax_calculator", finding.data[:span_name]
    assert_equal [ 2, 355.0 ], finding.data.values_at(:traces_examined, :self_ms_per_request)
    assert_match(/\AAcross 2 traces of POST \/orders \(405 ms each on average\)/, finding.claim)
    assert_equal [ "search_traces", "get_trace", "get_trace" ], finding.evidence.map(&:operation)
    assert_equal "{ fake traceql }", finding.evidence.first.query
    operation, arguments = adapter.calls.first
    assert_equal [ :search_traces, "POST /orders", "shop", "v2", 300, 5 ], [ operation, *arguments.values_at(:endpoint, :service, :release, :min_duration_ms, :limit) ]
  end

  def test_fewer_traces_than_requested_is_reported_as_thin_evidence
    adapter = FakeAdapters::Traces.new(traces: [ slow_checkout_trace(1) ])

    report = Analyzer.new(traces: adapter).for_endpoint(window: window, endpoint: "POST /orders", sample: 5)

    assert_includes report.limits, "Only 1 of the 5 requested traces matched; the result rests on few samples."
  end

  def test_no_matching_traces_is_reported
    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_endpoint(window: window, endpoint: "POST /orders")

    assert_empty report.findings
    assert_includes report.limits, "No traces matched, so nothing could be examined."
  end

  def test_a_trace_that_aged_out_between_search_and_fetch_is_skipped_and_reported
    first = slow_checkout_trace(1)
    second = slow_checkout_trace(2)
    adapter = FakeAdapters::Traces.new(traces: [ first, second ], missing: [ second.id ])

    report = Analyzer.new(traces: adapter).for_endpoint(window: window, endpoint: "POST /orders", sample: 2)

    assert_equal [ 1 ], report.findings.map { |finding| finding.data[:traces_examined] }.uniq
    assert_includes report.limits, "1 matching trace(s) could not be fetched; they may have aged out."
  end

  def test_requests_with_no_duration_do_not_divide_by_zero
    instant = trace(1, span(1, "GET /x", from: 0, length: 0, kind: :server))

    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(instant)

    assert_empty report.findings
    assert_includes report.limits, "The requests have no measurable duration."
  end

  def test_it_needs_the_traces_capability
    assert_raises(Toolkit::Unsupported) { Analyzer.new(traces: FakeAdapters::Metrics.new).for_endpoint(window: window, endpoint: "x") }
  end
end
