require "test_helper"

class RepeatedQueriesTest < Minitest::Test
  Analyzer = Toolkit::Analyzers::RepeatedQueries

  ITEMS = 'SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = ?'.freeze
  PRODUCT = 'SELECT "products".* FROM "products" WHERE "products"."id" = ? LIMIT ?'.freeze

  # A request span plus `count` SQL spans with the given statement, each `each_ms` long.
  def request_with(id, statements)
    root = span("a#{id}", "GET /orders", from: 0, length: 500, kind: :server)
    queries = statements.flat_map.with_index do |(statement, count, each_ms), group|
      Array.new(count) { |index| span("#{group}#{index}#{id}".to_i(36), "SELECT x", from: index, length: each_ms, parent: "a#{id}", kind: :client, attributes: { "db.statement" => statement }) }
    end
    trace(id, root, *queries)
  end

  def test_finds_a_statement_that_runs_many_times_in_one_request
    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(request_with(1, [ [ ITEMS, 50, 0.8 ] ]))

    finding = only(report.findings)
    assert_equal :repeated_query, finding.kind
    assert_equal [ ITEMS, 50, 50, 40.0 ], finding.data.values_at(:statement, :runs_per_request, :max_runs, :total_ms_per_request)
    assert_includes finding.claim, "ran 50 times per request, taking 40 ms in total"
    assert_includes finding.data[:hint], "N+1"
  end

  # What real traces look like: Rails puts the value in the SQL text, so no two statements are identical.
  def test_finds_a_loop_even_when_every_statement_has_a_different_value_in_it
    root = span("a1", "GET /orders", from: 0, length: 300, kind: :server)
    loop_queries = (1..30).map do |number|
      span(number + 100, "SELECT order_items", from: number, length: 1, parent: "a1", kind: :client,
        attributes: { "db.statement" => %(SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = #{500 + number} /*action='index'*/) })
    end

    finding = only(Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(trace(1, root, *loop_queries)).findings)

    assert_equal 30, finding.data[:runs_per_request]
    assert_equal %(SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = ?), finding.data[:statement]
  end

  def test_the_finding_never_contains_the_literal_values_from_the_traces
    root = span("a1", "GET /users", from: 0, length: 100, kind: :server)
    lookups = (1..6).map do |number|
      span(number + 100, "SELECT users", from: number, length: 1, parent: "a1", kind: :client,
        attributes: { "db.statement" => %(SELECT * FROM "users" WHERE "email" = 'person#{number}@example.com') })
    end

    finding = only(Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(trace(1, root, *lookups)).findings)

    refute_includes JSON.generate(finding.to_h), "@example.com"
  end

  def test_a_statement_that_runs_a_few_times_is_normal
    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(request_with(1, [ [ ITEMS, 4, 1 ] ]))

    assert_empty report.findings
  end

  def test_the_threshold_can_be_changed
    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(request_with(1, [ [ ITEMS, 4, 1 ] ]), threshold: 3)

    assert_equal 1, report.findings.size
  end

  def test_different_statements_are_counted_separately_and_ordered_by_time_taken
    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(request_with(1, [ [ PRODUCT, 30, 0.1 ], [ ITEMS, 10, 2 ] ]))

    assert_equal [ ITEMS, PRODUCT ], report.findings.map { |finding| finding.data[:statement] }
  end

  def test_spans_without_a_statement_are_ignored
    root = span(1, "GET /x", from: 0, length: 100, kind: :server)
    plain = Array.new(10) { |index| span(index + 2, "render", from: index, length: 1, parent: 1) }

    assert_empty Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(trace(1, root, *plain)).findings
  end

  def test_across_traces_it_uses_the_median_per_request
    traces = [ request_with(1, [ [ ITEMS, 10, 1 ] ]), request_with(2, [ [ ITEMS, 12, 1 ] ]), request_with(3, [ [ ITEMS, 40, 1 ] ]) ]
    adapter = FakeAdapters::Traces.new(traces: traces)

    report = Analyzer.new(traces: adapter).for_endpoint(window: window, endpoint: "GET /orders")

    finding = only(report.findings)
    assert_equal [ 12, 40, 3 ], finding.data.values_at(:runs_per_request, :max_runs, :traces_examined)
    assert_match(/\AAcross 3 traces of GET \/orders/, finding.claim)
  end

  def test_a_trace_without_the_statement_counts_as_zero_runs_in_the_median
    traces = [ request_with(1, [ [ ITEMS, 20, 1 ] ]), request_with(2, [ [ PRODUCT, 1, 1 ] ]), request_with(3, [ [ PRODUCT, 1, 1 ] ]) ]
    adapter = FakeAdapters::Traces.new(traces: traces)

    report = Analyzer.new(traces: adapter).for_endpoint(window: window, endpoint: "GET /orders")

    assert_empty report.findings # in two of three requests the statement never ran, so the median is 0
  end

  def test_long_statements_are_shortened_in_the_claim_but_kept_whole_in_the_data
    long_statement = "SELECT #{(1..60).map { |n| "column_#{n}" }.join(', ')} FROM wide_table WHERE id = ?"

    finding = only(Analyzer.new(traces: FakeAdapters::Traces.new).for_trace(request_with(1, [ [ long_statement, 6, 1 ] ])).findings)

    assert_includes finding.claim, "..."
    assert_operator finding.claim.length, :<, long_statement.length
    assert_equal long_statement, finding.data[:statement]
  end

  def test_for_endpoint_cites_the_search_and_each_trace
    adapter = FakeAdapters::Traces.new(traces: [ request_with(1, [ [ ITEMS, 10, 1 ] ]), request_with(2, [ [ ITEMS, 10, 1 ] ]) ])

    finding = only(Analyzer.new(traces: adapter).for_endpoint(window: window, endpoint: "GET /orders", release: "v1").findings)

    assert_equal [ "search_traces", "get_trace", "get_trace" ], finding.evidence.map(&:operation)
    assert_equal "v1", finding.evidence.first.filters[:release]
  end

  def test_no_traces_is_reported_as_nothing_examined
    report = Analyzer.new(traces: FakeAdapters::Traces.new).for_endpoint(window: window, endpoint: "GET /orders")

    assert_empty report.findings
    assert_includes report.limits, "No traces matched, so nothing could be examined."
  end

  def test_it_needs_the_traces_capability
    assert_raises(Toolkit::Unsupported) { Analyzer.new(traces: FakeAdapters::Metrics.new) }
  end
end
