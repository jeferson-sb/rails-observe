require "test_helper"

class OtlpTraceParserTest < Minitest::Test
  Parser = RailsObserve::Toolkit::Adapters::OtlpTraceParser
  Ids = RailsObserve::Toolkit::Adapters::Ids
  FIXTURES = File.expand_path("../fixtures", __dir__)

  def fixture(name)
    JSON.parse(File.read(File.join(FIXTURES, name)))
  end

  def test_parses_a_real_failed_request
    trace = Parser.parse(fixture("tempo_trace_error.json"))

    assert_equal 27, trace.spans.size
    assert_equal 1, trace.spans.count { |span| span.kind == :server }
    assert_equal 2, trace.spans.count { |span| span.kind == :client }
    assert_match(/\A\h{32}\z/, trace.id)
    assert_equal trace.id, trace.raw["batches"].first["scopeSpans"].first["spans"].first.then { |raw| Ids.from_base64(raw["traceId"], width: 32) }
  end

  def test_the_root_span_is_the_request_and_carries_the_exception
    trace = Parser.parse(fixture("tempo_trace_error.json"))
    root = trace.root

    assert_equal [ "POST /orders", :server, :error ], [ root.name, root.kind, root.status ]
    assert root.root?
    assert root.error?
    assert_equal [ root ], trace.error_spans
    exception = only(root.events)
    assert_equal "exception", exception.name
    assert_equal "NoMethodError", exception.attributes["exception.type"]
    assert_includes exception.attributes["exception.stacktrace"], "app/services/place_order.rb:43"
  end

  def test_resource_attributes_carry_the_service_and_release
    span = Parser.parse(fixture("tempo_trace_error.json")).root

    assert_equal "ecommerce", span.service
    assert_equal "v2-bbbb222", span.release
    assert_equal "development", span.resource["deployment.environment.name"]
    assert_equal 1, span.resource["rails_observe.contract_version"]
  end

  def test_span_ids_are_lowercase_hex_and_parents_point_at_spans_in_the_trace
    trace = Parser.parse(fixture("tempo_trace_error.json"))
    ids = trace.spans.map(&:id)

    assert(ids.all? { |id| id.match?(/\A\h{16}\z/) && id == id.downcase })
    assert_equal ids.uniq, ids
    assert(trace.spans.all? { |span| span.root? || ids.include?(span.parent_id) })
    assert_equal 1, trace.spans.count(&:root?)
  end

  def test_children_and_durations
    trace = Parser.parse(fixture("tempo_trace_error.json"))
    root = trace.root

    assert_operator trace.children_of(root).size, :>=, 1
    assert_operator root.duration_ms, :>, 0
    assert_operator trace.duration_ms, :>=, root.duration_ms
    assert_in_delta root.duration_ms / 1000.0, root.end_time - root.start_time, 0.001
  end

  def test_a_leading_zero_trace_id_keeps_its_zero
    trace = Parser.parse(fixture("tempo_trace_ok.json"))

    assert_equal "01366a83a8b3f7007d03cc7c4ddc5321", trace.id
  end

  def test_sql_spans_keep_the_attributes_the_gem_gives_them
    trace = Parser.parse(fixture("tempo_trace_ok.json"))
    sql = trace.spans.find { |span| span.kind == :client }

    assert_equal "SELECT products", sql.name
    assert_equal [ "sqlite", "SELECT", "products" ], sql.attributes.values_at("db.system", "db.operation", "db.sql.table")
    assert_includes sql.attributes["db.statement"], "products"
  end

  def test_spans_without_attributes_or_status_get_empty_and_unset
    trace = Parser.parse(fixture("tempo_trace_ok.json"))
    bare = trace.spans.find { |span| span.attributes.empty? }

    refute_nil bare
    assert_equal :unset, bare.status
    assert_equal [], bare.events
    assert_empty trace.error_spans
  end

  def test_a_url_template_gets_the_trace_id
    trace = Parser.parse(fixture("tempo_trace_ok.json"), url_template: "https://grafana.example/trace/{trace_id}")

    assert_equal "https://grafana.example/trace/01366a83a8b3f7007d03cc7c4ddc5321", trace.url
    assert_nil Parser.parse(fixture("tempo_trace_ok.json")).url
  end

  def test_decodes_every_otlp_value_type
    wrapped = ->(value) { { "batches" => [ { "resource" => {}, "scopeSpans" => [ { "spans" => [ span_with(value) ] } ] } ] } }
    attributes = [
      { "key" => "s", "value" => { "stringValue" => "text" } },
      { "key" => "i", "value" => { "intValue" => "9007199254740993" } },
      { "key" => "d", "value" => { "doubleValue" => 1.5 } },
      { "key" => "b", "value" => { "boolValue" => true } },
      { "key" => "a", "value" => { "arrayValue" => { "values" => [ { "stringValue" => "x" }, { "intValue" => "2" } ] } } },
      { "key" => "k", "value" => { "kvlistValue" => { "values" => [ { "key" => "inner", "value" => { "stringValue" => "y" } } ] } } },
      { "key" => "empty", "value" => {} }
    ]

    decoded = Parser.parse(wrapped.call(attributes)).spans.first.attributes

    assert_equal({ "s" => "text", "i" => 9_007_199_254_740_993, "d" => 1.5, "b" => true, "a" => [ "x", 2 ], "k" => { "inner" => "y" }, "empty" => nil }, decoded)
  end

  def test_unknown_kinds_and_statuses_fall_back_instead_of_failing
    payload = { "batches" => [ { "scopeSpans" => [ { "spans" => [ span_with([], "kind" => "SPAN_KIND_NEW", "status" => { "code" => "STATUS_CODE_NEW" }) ] } ] } ] }

    span = Parser.parse(payload).spans.first

    assert_equal [ :internal, :unset ], [ span.kind, span.status ]
  end

  def test_accepts_the_resource_spans_key_of_newer_tempo_versions
    payload = { "resourceSpans" => [ { "scopeSpans" => [ { "spans" => [ span_with([]) ] } ] } ] }

    assert_equal 1, Parser.parse(payload).spans.size
  end

  def test_a_payload_without_spans_is_an_invalid_response
    assert_raises(Transport::InvalidResponse) { Parser.parse({}) }
    assert_raises(Transport::InvalidResponse) { Parser.parse({ "batches" => [] }) }
    assert_raises(Transport::InvalidResponse) { Parser.parse({ "batches" => [ { "scopeSpans" => [ { "spans" => [] } ] } ] }) }
  end

  def test_an_id_that_is_not_base64_is_an_invalid_response
    payload = { "batches" => [ { "scopeSpans" => [ { "spans" => [ span_with([], "spanId" => "!!!not base64!!!") ] } ] } ] }

    assert_raises(Transport::InvalidResponse) { Parser.parse(payload) }
  end

  def test_id_helpers
    assert_equal "01366a83a8b3f7007d03cc7c4ddc5321", Ids.trace_from_hex("1366a83a8b3f7007d03cc7c4ddc5321")
    assert_equal "5b8aa5a2d2c872e8321cf37308d69df2", Ids.trace_from_hex("5B8AA5A2D2C872E8321CF37308D69DF2")
    assert_equal "00000000000000ab", Ids.span_from_hex("ab")
    assert_equal "01366a83a8b3f7007d03cc7c4ddc5321", Ids.from_base64("ATZqg6iz9wB9A8x8TdxTIQ==", width: 32)
  end

  private
    def span_with(attributes, overrides = {})
      {
        "traceId" => "ATZqg6iz9wB9A8x8TdxTIQ==", "spanId" => "evrROK0K19A=", "name" => "x", "kind" => "SPAN_KIND_SERVER",
        "startTimeUnixNano" => "1000000000", "endTimeUnixNano" => "2000000000", "attributes" => attributes
      }.merge(overrides)
    end
end
