require "test_helper"
require "rails_observe/toolkit/mcp"

# `explain_exceptions` with source "sentry", through the MCP server and through the CLI.
class ExplainFromSentryTest < Minitest::Test
  Cli = RailsObserve::Toolkit::Cli
  Mcp = RailsObserve::Toolkit::Mcp
  Backends = Struct.new(:metrics, :traces, :source, :errors)
  NOW = Time.utc(2026, 12, 10, 12, 0, 0)

  def errors
    FakeAdapters::Errors.new(issues: [ issue ], events: { "1234" => error_event })
  end

  def backends(errors: self.errors)
    Backends.new(FakeAdapters::Metrics.new, FakeAdapters::Traces.new, nil, errors)
  end

  def server(errors: self.errors)
    config = Cli::Config.new({ "service" => "shop" }, env: {})
    server = Mcp::Server.new(config: config, now: -> { NOW }, backends: -> { backends(errors: errors) })
    server.handle_json(JSON.generate(jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } }))
    server
  end

  def call(server, arguments)
    JSON.parse(server.handle_json(JSON.generate(jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "explain_exceptions", arguments: arguments })))
  end

  def test_the_tool_explains_sentry_issues
    response = call(server, { source: "sentry" })

    refute response.dig("result", "isError")
    finding = JSON.parse(response.dig("result", "content", 0, "text")).dig("result", "findings", 0)
    assert_equal "NoMethodError", finding.dig("data", "exception_class")
    assert_equal "SHOP-1", finding.dig("data", "tracker", "issue")
    assert_equal "list_issues", finding.dig("evidence", 0, "operation")
  end

  def test_a_trace_id_or_endpoint_with_sentry_is_refused_not_ignored
    [ { source: "sentry", trace_id: "a" * 32 }, { source: "sentry", endpoint: "POST /orders" } ].each do |arguments|
      response = call(server, arguments)

      assert response.dig("result", "isError"), arguments.inspect
      assert_includes response.dig("result", "content", 0, "text"), "only with source traces"
    end
  end

  def test_the_sample_for_sentry_is_a_small_number_of_issues
    errors = self.errors
    call(server(errors: errors), { source: "sentry", sample: 7 })

    assert_equal 7, errors.calls.first.last[:limit]
    assert call(server, { source: "sentry", sample: 50 }).dig("result", "isError"), "more than 20 issues is refused"
  end

  def run_cli(*argv)
    out = StringIO.new
    err = StringIO.new
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, Cli::Config::FILENAME), "service: shop\n")
      status = Cli::App.new(env: {}, out: out, err: err, cwd: dir, now: -> { NOW }, backends: backends).run(argv)
      [ status, out.string, err.string ]
    end
  end

  def test_the_cli_explains_from_sentry
    status, out, = run_cli("explain", "--from", "sentry")

    assert_equal 0, status
    assert_includes out, "NoMethodError"
    assert_includes out, "SHOP-1: 214 event(s) for 31 user(s)"
  end

  def test_the_cli_refuses_trace_and_endpoint_with_sentry
    [ [ "--trace", "a" * 32 ], [ "--endpoint", "POST /orders" ] ].each do |flag|
      status, _, err = run_cli("explain", "--from", "sentry", *flag)

      assert_equal 2, status
      assert_includes err, "only with --from traces"
    end
  end
end
