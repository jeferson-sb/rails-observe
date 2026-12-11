require "test_helper"
require "rails_observe/toolkit/mcp"

# The two places the toolkit hands a report to the outside, the CLI and the MCP server, each with a secret planted in
# the source code next to the failing line and an email in the exception: neither may let them through.
class RedactionBoundariesTest < Minitest::Test
  Cli = RailsObserve::Toolkit::Cli
  StaticBackends = Struct.new(:metrics, :traces, :source)
  NOW = Time.utc(2026, 12, 10, 12, 0, 0)
  SETTINGS = <<~'YAML'.freeze
    service: shop
    redaction:
      keys: [cpf]
      patterns: ['\b\d{3}\.\d{3}\.\d{3}-\d{2}\b']
  YAML

  def failing_trace
    stack = "/rails/app/services/place_order.rb:43:in 'PlaceOrder#discount_percent': boom (NoMethodError)\n\tfrom /rails/app/services/place_order.rb:20:in 'PlaceOrder#call'"
    root = span("a1", "POST /orders", from: 0, length: 10, kind: :server, status: :error, events: [
      exception_event("NoMethodError", "Email ana@example.com is taken, cpf=123.456.789-00, document 987.654.321-00", stack)
    ])
    trace(1, root)
  end

  # A checkout whose line 44 (inside the code shown around line 43) holds a secret.
  def with_source
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "app/services"))
      lines = (1..60).map { |number| { 43 => "      coupon.percent_off", 44 => %(      API_KEY = "sk-live-abcdef123456"), 45 => "      # call support@example.com" }.fetch(number, "      # line #{number}") }
      File.write(File.join(dir, "app/services/place_order.rb"), lines.join("\n") + "\n")
      yield Toolkit::Source::Checkout.new(root: dir)
    end
  end

  def run_cli(*argv, source:)
    out = StringIO.new
    err = StringIO.new
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, Cli::Config::FILENAME), SETTINGS)
      backends = StaticBackends.new(FakeAdapters::Metrics.new, FakeAdapters::Traces.new(traces: [ failing_trace ]), source)
      status = Cli::App.new(env: {}, out: out, err: err, cwd: dir, now: -> { NOW }, backends: backends).run(argv)
      [ status, out.string, err.string ]
    end
  end

  SECRETS = %w[ana@example.com sk-live-abcdef123456 123.456.789-00 987.654.321-00 support@example.com].freeze

  def test_the_cli_text_output_hides_secrets_in_messages_and_in_source_code
    with_source do |source|
      status, out, = run_cli("explain", source: source)

      assert_equal 0, status
      SECRETS.each { |secret| refute_includes out, secret, "#{secret} leaked into the text output" }
      assert_includes out, "[email]"
      assert_includes out, "API_KEY = [redacted]"
      assert_includes out, "> 43 |       coupon.percent_off" # the code itself is untouched
    end
  end

  def test_the_cli_json_output_hides_them_too
    with_source do |source|
      _, out, = run_cli("explain", "--json", "--evidence", source: source)

      SECRETS.each { |secret| refute_includes out, secret, "#{secret} leaked into the JSON output" }
      assert_equal "NoMethodError", JSON.parse(out).dig("result", "findings", 0, "data", "exception_class")
    end
  end

  def test_the_mcp_server_hides_them_in_what_it_returns_to_an_agent
    with_source do |source|
      server = Toolkit::Mcp::Server.new(
        config: Cli::Config.new(YAML.safe_load(SETTINGS), env: {}), now: -> { NOW },
        backends: -> { StaticBackends.new(FakeAdapters::Metrics.new, FakeAdapters::Traces.new(traces: [ failing_trace ]), source) }
      )
      server.handle_json(JSON.generate(jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } }))

      response = server.handle_json(JSON.generate(jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "explain_exceptions", arguments: {} }))

      text = JSON.parse(response).dig("result", "content", 0, "text")
      SECRETS.each { |secret| refute_includes text, secret, "#{secret} leaked to the agent" }
      assert_includes text, "API_KEY = [redacted]"
      assert_equal "NoMethodError", JSON.parse(text).dig("result", "findings", 0, "data", "exception_class")
    end
  end
end
