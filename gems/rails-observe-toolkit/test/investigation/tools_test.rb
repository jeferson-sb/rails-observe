require "test_helper"
require "rails_observe/toolkit/mcp"

class InvestigationToolsTest < Minitest::Test
  Investigation = RailsObserve::Toolkit::Investigation
  Mcp = RailsObserve::Toolkit::Mcp
  StaticBackends = Struct.new(:metrics, :traces, :source)
  NOW = Time.utc(2026, 12, 10, 12, 0, 0)

  def config
    RailsObserve::Toolkit::Cli::Config.new({ "service" => "shop" }, env: {})
  end

  def metrics
    FakeAdapters::Metrics.new(latency: [ series(name: "latency_p95", labels: { "endpoint" => "POST /orders" }, values: [ 390, 400, 410 ]) ])
  end

  def tools(max_calls: 3, metrics: self.metrics, ledger: Investigation::Ledger.new)
    backends = StaticBackends.new(metrics, FakeAdapters::Traces.new, nil)
    Investigation::Tools.new(config: config, backends: backends, now: NOW, ledger: ledger, max_calls: max_calls)
  end

  def tool(tools, name)
    tools.model_tools.find { |candidate| candidate.name == name }
  end

  def test_offers_exactly_the_catalog_the_mcp_server_serves
    names = tools.model_tools.map(&:name)

    assert_equal Mcp::Catalog.tools.map(&:name), names
    assert_equal %w[list_releases slowest_endpoints compare_releases self_time_breakdown repeated_queries explain_exceptions], names
  end

  def test_each_tool_has_a_closed_json_schema
    tools.model_tools.each do |model_tool|
      assert_equal "object", model_tool.schema["type"], model_tool.name
      assert_equal false, model_tool.schema["additionalProperties"], model_tool.name
      assert_kind_of Hash, model_tool.schema["properties"]
    end
  end

  def test_a_call_returns_the_envelope_with_ids_on_the_findings_and_records_them
    ledger = Investigation::Ledger.new
    set = tools(ledger: ledger)

    text = tool(set, "slowest_endpoints").call.call({ "limit" => 1 })

    payload = JSON.parse(text)
    assert_equal "F1", payload.dig("result", "findings", 0, "id")
    assert_includes payload["untrusted_data_notice"], "untrusted"
    assert_equal [ "F1" ], ledger.entries.map(&:id)
    assert_includes ledger.find("F1").claim, "POST /orders"
  end

  def test_the_model_cannot_pass_an_argument_the_tool_does_not_declare
    text = tool(tools, "slowest_endpoints").call.call({ "query" => "up" })

    assert_includes JSON.parse(text)["error"], "unknown argument"
  end

  def test_an_argument_out_of_range_is_an_error_the_model_can_read
    text = tool(tools, "slowest_endpoints").call.call({ "limit" => 500 })

    assert_includes JSON.parse(text)["error"], "limit"
  end

  def test_a_backend_failure_becomes_a_redacted_error_for_the_model_not_an_exception
    broken = Class.new(RailsObserve::Toolkit::Adapters::Base) do
      const_set(:CAPABILITIES, %i[metrics deploys].freeze)
      %i[latency throughput error_rate list_deploys].each do |operation|
        define_method(operation) { |*, **| raise RailsObserve::Toolkit::Transport::ConnectionFailed, "could not reach prometheus with token=abc123 for ana@example.com" }
      end
    end.new

    text = tool(tools(metrics: broken), "slowest_endpoints").call.call({})

    error = JSON.parse(text)["error"]
    assert_includes error, "could not reach prometheus"
    refute_includes error, "abc123"
    refute_includes error, "ana@example.com"
  end

  def test_the_call_budget_covers_all_tools_and_a_spent_budget_says_to_conclude
    set = tools(max_calls: 2)

    set.model_tools.first(2).each { |model_tool| model_tool.call.call({}) }
    third = tool(set, "compare_releases").call.call({})

    assert_includes JSON.parse(third)["error"], "budget"
    assert_equal 2, set.calls
  end

  def test_a_spent_budget_never_reaches_the_backend
    adapter = metrics
    set = tools(max_calls: 0, metrics: adapter)

    tool(set, "slowest_endpoints").call.call({})

    assert_empty adapter.calls
  end

  def test_an_identical_repeat_is_answered_from_the_ledger_without_querying_or_spending_budget
    adapter = metrics
    set = tools(max_calls: 2, metrics: adapter)
    first = tool(set, "slowest_endpoints").call.call({ "limit" => 1 })
    queried = adapter.calls.size

    repeat = tool(set, "slowest_endpoints").call.call({ "limit" => 1 })

    message = JSON.parse(repeat)["repeated_call"]
    assert_includes message, "F1"
    assert_includes message, "Nothing was queried again"
    assert_equal queried, adapter.calls.size
    assert_equal 1, set.calls
    assert_includes first, "\"id\":\"F1\""
  end

  def test_arguments_in_another_order_or_as_symbols_still_count_as_a_repeat
    adapter = metrics
    set = tools(metrics: adapter)
    tool(set, "slowest_endpoints").call.call({ "limit" => 2, "percentile" => 0.9 })
    queried = adapter.calls.size

    again = tool(set, "slowest_endpoints").call.call({ percentile: 0.9, limit: 2 })

    assert JSON.parse(again).key?("repeated_call")
    assert_equal queried, adapter.calls.size
  end

  def test_different_arguments_or_a_different_tool_are_new_calls
    set = tools(max_calls: 5)
    tool(set, "slowest_endpoints").call.call({ "limit" => 1 })

    different = tool(set, "slowest_endpoints").call.call({ "limit" => 2 })
    other = tool(set, "list_releases").call.call({})

    refute JSON.parse(different).key?("repeated_call")
    refute JSON.parse(other).key?("repeated_call")
    assert_equal 3, set.calls
  end

  def test_a_failed_call_is_not_remembered_so_it_can_be_tried_again
    set = tools
    first = tool(set, "slowest_endpoints").call.call({ "limit" => 500 })
    second = tool(set, "slowest_endpoints").call.call({ "limit" => 500 })

    assert JSON.parse(first).key?("error")
    assert JSON.parse(second).key?("error")
    refute JSON.parse(second).key?("repeated_call")
    assert_equal 2, set.calls
  end

  def test_a_repeat_is_still_answered_when_the_budget_is_spent
    set = tools(max_calls: 1)
    tool(set, "slowest_endpoints").call.call({})

    repeat = tool(set, "slowest_endpoints").call.call({})

    assert JSON.parse(repeat).key?("repeated_call")
  end

  def test_releases_are_recorded_as_one_citable_entry
    ledger = Investigation::Ledger.new
    adapter = FakeAdapters::Metrics.new(deploys: [ deploy("v1", minutes_in: 0), deploy("v2", minutes_in: 30) ])

    text = tool(tools(metrics: adapter, ledger: ledger), "list_releases").call.call({})

    assert_equal %w[R1 R1], JSON.parse(text).dig("result").map { |release| release["id"] }
    assert ledger.known?("R1")
  end
end
