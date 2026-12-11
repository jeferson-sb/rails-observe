require "test_helper"
require "open3"
require "timeout"

# The real thing: `rails-observe mcp` as a subprocess, spoken to as an MCP client would, over its standard input and
# output, with fake Tempo and Prometheus servers behind it. Everything in this file goes through the real executable,
# the real gem, the real transport and the real HTTP clients.
class McpStdioTest < Minitest::Test
  LIB = File.expand_path("../../lib", __dir__)
  EXE = File.expand_path("../../exe/rails-observe", __dir__)
  FIXTURES = File.expand_path("../fixtures", __dir__)

  def prometheus_handler(verbs)
    lambda do |request|
      verbs << [ request.verb, request.path ]
      next [ 200, {}, "ready" ] if request.path == "/-/ready"

      json_response({ "status" => "success", "data" => { "resultType" => "matrix", "result" => [
        { "metric" => { "span_name" => "POST /orders" }, "values" => [ [ 1_700_000_000, "0.4" ], [ 1_700_000_060, "0.41" ], [ 1_700_000_120, "0.39" ] ] }
      ] } })
    end
  end

  def tempo_handler(verbs)
    trace = File.read(File.join(FIXTURES, "tempo_trace_error.json"))
    lambda do |request|
      verbs << [ request.verb, request.path ]
      case request.path
      when "/api/search" then json_response({ "traces" => [ { "traceID" => "267c0c209bd43e13750586236584804c", "rootTraceName" => "POST /orders", "startTimeUnixNano" => "1796930561146093381", "durationMs" => 95 } ] })
      when %r{\A/api/traces/} then [ 200, { "Content-Type" => "application/json" }, trace ]
      else [ 200, {}, "ready" ]
      end
    end
  end

  # Starts the server process and yields a small client: send(message) and read -> parsed message.
  def with_mcp
    verbs = []
    tempo = FakeHttpServer.new(&tempo_handler(verbs))
    prometheus = FakeHttpServer.new(&prometheus_handler(verbs))
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, ".rails-observe.yml"), "service: shop\nmax_calls: 20\nbackends:\n  tempo:\n    url: #{tempo.url}\n  prometheus:\n    url: #{prometheus.url}\n")
      Open3.popen3("ruby", "-I", LIB, EXE, "mcp", chdir: dir) do |stdin, stdout, stderr, wait|
        yield Client.new(stdin, stdout), verbs, stderr
        stdin.close
        assert Timeout.timeout(10) { wait.value }.success?, "the server should exit cleanly when its input closes"
      end
    end
  ensure
    tempo&.stop
    prometheus&.stop
  end

  class Client
    attr_reader :raw_lines

    def initialize(stdin, stdout)
      @stdin = stdin
      @stdout = stdout
      @raw_lines = []
      @next_id = 0
    end

    def request(method, params = nil)
      @next_id += 1
      @stdin.puts(JSON.generate({ jsonrpc: "2.0", id: @next_id, method: method, params: params }.compact))
      read
    end

    def notify(method)
      @stdin.puts(JSON.generate(jsonrpc: "2.0", method: method))
    end

    def read
      line = Timeout.timeout(10) { @stdout.gets }
      @raw_lines << line
      JSON.parse(line)
    end
  end

  def initialize_session(client)
    response = client.request("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "1" } })
    client.notify("notifications/initialized")
    response
  end

  def test_an_agent_can_list_and_call_the_tools_over_standard_input_and_output
    with_mcp do |client, verbs|
      info = initialize_session(client)
      tools = client.request("tools/list").dig("result", "tools").map { |tool| tool["name"] }
      releases = client.request("tools/call", { name: "slowest_endpoints", arguments: { window: "1h" } })
      explanation = client.request("tools/call", { name: "explain_exceptions", arguments: { endpoint: "POST /orders" } })

      assert_equal "rails-observe", info.dig("result", "serverInfo", "name")
      assert_equal 6, tools.size
      slowest = JSON.parse(releases.dig("result", "content", 0, "text"))
      assert_equal "slow_endpoint", slowest.dig("result", "findings", 0, "kind")
      exception = JSON.parse(explanation.dig("result", "content", 0, "text"))
      assert_equal "NoMethodError", exception.dig("result", "findings", 0, "data", "exception_class")
      refute_empty verbs
    end
  end

  def test_everything_the_server_sends_to_standard_output_is_a_protocol_message
    with_mcp do |client, _, _|
      initialize_session(client)
      client.request("tools/list")
      client.request("tools/call", { name: "list_releases", arguments: {} })

      assert_equal 3, client.raw_lines.size
      assert(client.raw_lines.all? { |line| JSON.parse(line)["jsonrpc"] == "2.0" })
    end
  end

  def test_the_server_only_ever_reads_from_the_backends
    with_mcp do |client, verbs, _|
      initialize_session(client)
      %w[list_releases slowest_endpoints compare_releases].each { |tool| client.request("tools/call", { name: tool, arguments: {} }) }
      client.request("tools/call", { name: "self_time_breakdown", arguments: { endpoint: "POST /orders" } })
      client.request("tools/call", { name: "explain_exceptions", arguments: {} })

      assert_operator verbs.size, :>, 5
      assert_equal [ "GET" ], verbs.map(&:first).uniq
    end
  end

  def test_a_bad_call_is_an_error_result_and_the_server_keeps_serving
    with_mcp do |client, _, _|
      initialize_session(client)

      bad = client.request("tools/call", { name: "slowest_endpoints", arguments: { query: "up" } })
      good = client.request("tools/call", { name: "list_releases", arguments: {} })

      assert bad.dig("result", "isError")
      refute good.dig("result", "isError")
    end
  end

  def test_each_tool_call_gets_a_fresh_call_budget
    with_mcp do |client, verbs, _|
      initialize_session(client)
      # slowest_endpoints makes 3 backend calls; with max_calls 20 the budget would run out after 6 calls if it
      # were shared by the whole session.
      results = Array.new(10) { client.request("tools/call", { name: "slowest_endpoints", arguments: {} }) }

      assert(results.none? { |result| result.dig("result", "isError") })
      assert_operator verbs.size, :>=, 30
    end
  end

  def test_without_the_mcp_gem_the_server_explains_how_to_install_it_instead_of_a_backtrace
    Dir.mktmpdir do |dir|
      # An empty gem directory and no bundler: `require "mcp"` fails as it does on a machine without the gem.
      without_gems = { "GEM_HOME" => dir, "GEM_PATH" => dir, "RUBYOPT" => nil, "RUBYLIB" => nil, "BUNDLE_GEMFILE" => nil }
      stdout, stderr, status = Open3.capture3(without_gems, "ruby", "-I", LIB, EXE, "mcp", chdir: dir)

      assert_equal 2, status.exitstatus
      assert_empty stdout
      assert_includes stderr, "the mcp gem is not installed"
      assert_includes stderr, "gem install mcp"
      refute_includes stderr, ".rb:"
    end
  end

  def test_the_other_commands_do_not_need_the_mcp_gem_at_all
    Dir.mktmpdir do |dir|
      without_gems = { "GEM_HOME" => dir, "GEM_PATH" => dir, "RUBYOPT" => nil, "RUBYLIB" => nil, "BUNDLE_GEMFILE" => nil }
      stdout, _, status = Open3.capture3(without_gems, "ruby", "-I", LIB, EXE, "--version", chdir: dir)

      assert status.success?
      assert_includes stdout, "rails-observe"
    end
  end

  def test_a_missing_settings_file_for_the_server_fails_fast_with_a_message_on_standard_error
    Dir.mktmpdir do |dir|
      _, stderr, status = Open3.capture3("ruby", "-I", LIB, EXE, "--config", "nope.yml", "mcp", chdir: dir)

      refute status.success?
      assert_includes stderr, "no configuration file"
    end
  end
end
