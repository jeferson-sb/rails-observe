require "test_helper"
require "rails_observe/toolkit/mcp"

# `explain_exceptions` with source "logs", through the MCP server and through the CLI.
class ExplainFromLogsTest < Minitest::Test
  Cli = RailsObserve::Toolkit::Cli
  Mcp = RailsObserve::Toolkit::Mcp
  Backends = Struct.new(:metrics, :traces, :source, :logs)
  NOW = Time.utc(2026, 12, 10, 12, 0, 0)

  FRAME = { "kind" => "app", "path" => "app/services/place_order.rb", "line" => 43, "label" => "PlaceOrder#discount_percent", "package" => nil }.freeze

  def crash(at: 0)
    log_event("exception.reported", at: at, trace_id: "a" * 32, payload: { "exception_class" => "NoMethodError", "message" => "boom", "fingerprint" => "fp1", "top_frame" => FRAME, "frames" => [ FRAME ] })
  end

  def backends(logs: FakeAdapters::Logs.new(events: [ crash ]))
    Backends.new(FakeAdapters::Metrics.new, FakeAdapters::Traces.new, nil, logs)
  end

  # ---- MCP

  def server(logs: FakeAdapters::Logs.new(events: [ crash ]))
    config = Cli::Config.new({ "service" => "shop" }, env: {})
    server = Mcp::Server.new(config: config, now: -> { NOW }, backends: -> { backends(logs: logs) })
    server.handle_json(JSON.generate(jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } }))
    server
  end

  def call(server, arguments)
    JSON.parse(server.handle_json(JSON.generate(jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "explain_exceptions", arguments: arguments })))
  end

  def test_the_tool_explains_exceptions_from_the_logs
    response = call(server, { source: "logs" })

    refute response.dig("result", "isError")
    result = JSON.parse(response.dig("result", "content", 0, "text"))["result"]
    assert_equal "NoMethodError", result.dig("findings", 0, "data", "exception_class")
    assert_equal "search_logs", result.dig("findings", 0, "evidence", 0, "operation")
  end

  def test_the_default_source_is_still_the_traces
    response = call(server, {})

    result = JSON.parse(response.dig("result", "content", 0, "text"))["result"]
    assert_empty result["findings"]
    assert(result["limits"].any? { |note| note.include?("No traces matched") }, "it must have searched the traces, not the logs")
  end

  def test_a_trace_id_or_endpoint_with_the_logs_is_refused_not_ignored
    [ { source: "logs", trace_id: "a" * 32 }, { source: "logs", endpoint: "POST /orders" } ].each do |arguments|
      response = call(server, arguments)

      assert response.dig("result", "isError"), arguments.inspect
      assert_includes response.dig("result", "content", 0, "text"), "only with source traces"
    end
  end

  def test_an_unknown_source_is_refused
    response = call(server, { source: "jaeger" })

    assert response.dig("result", "isError")
  end

  def test_the_schema_offers_the_two_sources
    spec = Mcp::Catalog.explain_exceptions

    assert_equal %w[traces logs sentry], spec.properties.dig(:source, :enum)
  end

  def test_the_sample_for_logs_may_be_larger_than_for_traces
    logs = FakeAdapters::Logs.new(events: [ crash ])

    call(server(logs: logs), { source: "logs", sample: 150 })

    assert_equal 150, only(logs.calls)[:limit]
  end

  # ---- CLI

  def run_cli(*argv, logs: FakeAdapters::Logs.new(events: [ crash ]))
    out = StringIO.new
    err = StringIO.new
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, Cli::Config::FILENAME), "service: shop\n")
      status = Cli::App.new(env: {}, out: out, err: err, cwd: dir, now: -> { NOW }, backends: backends(logs: logs)).run(argv)
      [ status, out.string, err.string ]
    end
  end

  def test_the_cli_explains_from_the_logs
    status, out, = run_cli("explain", "--from", "logs")

    assert_equal 0, status
    assert_includes out, "NoMethodError"
    assert_includes out, "exception event(s) examined"
  end

  def test_the_cli_refuses_trace_and_endpoint_with_the_logs
    [ [ "--trace", "a" * 32 ], [ "--endpoint", "POST /orders" ] ].each do |flag|
      status, _, err = run_cli("explain", "--from", "logs", *flag)

      assert_equal 2, status
      assert_includes err, "only with --from traces"
    end
  end

  def test_the_cli_refuses_an_unknown_source
    status, _, err = run_cli("explain", "--from", "jaeger")

    assert_equal 2, status
    assert_includes err, "jaeger"
  end

  def test_the_json_output_works_for_the_logs_too
    _, out, = run_cli("explain", "--from", "logs", "--json")

    assert_equal "NoMethodError", JSON.parse(out).dig("result", "findings", 0, "data", "exception_class")
  end
end
