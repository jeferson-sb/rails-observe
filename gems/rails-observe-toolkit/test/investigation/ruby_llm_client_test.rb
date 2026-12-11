require "test_helper"
require "rails_observe/toolkit/investigation/llm/ruby_llm_client"

# The real ruby_llm gem, talking to a fake Gemini on localhost: the whole request and response path is exercised without
# a key, a network or a cost. What the fake serves follows Gemini's generateContent format.
class RubyLlmClientTest < Minitest::Test
  Investigation = RailsObserve::Toolkit::Investigation
  Client = Investigation::Llm::RubyLlmClient
  API_KEY = "test-gemini-key-that-must-never-leak".freeze

  def settings(server, **overrides)
    Investigation::Settings.new(**{
      provider: "gemini", model: "test-model", api_key_env: "GEMINI_API_KEY", api_base: "#{server.url}/v1beta", allowed_services: [ "shop" ],
      max_tool_calls: 5, max_rounds: 4, max_total_tokens: 10_000, max_output_tokens: 777, timeout: 5
    }.merge(overrides))
  end

  def client(server, **overrides)
    Client.new(settings: settings(server, **overrides), api_key: API_KEY, logger: Logger.new(File::NULL))
  end

  def model_tool(received)
    schema = { "type" => "object", "properties" => { "limit" => { "type" => "integer", "description" => "how many" } }, "required" => [], "additionalProperties" => false }
    Investigation::ModelTool.new(name: "slowest_endpoints", description: "Rank endpoints", schema: schema, call: ->(arguments) { received << arguments; JSON.generate(findings: [ "ok" ]) })
  end

  def gemini_text(text, input: 10, output: 5)
    json_response({ candidates: [ { content: { role: "model", parts: [ { text: text } ] }, finishReason: "STOP" } ], usageMetadata: { promptTokenCount: input, candidatesTokenCount: output, totalTokenCount: input + output } })
  end

  def gemini_tool_call(name, args, input: 10, output: 5)
    json_response({ candidates: [ { content: { role: "model", parts: [ { functionCall: { name: name, args: args } } ] }, finishReason: "STOP" } ], usageMetadata: { promptTokenCount: input, candidatesTokenCount: output, totalTokenCount: input + output } })
  end

  def answered_tool?(request)
    request.json["contents"].any? { |content| content["parts"].any? { |part| part["functionResponse"] } }
  end

  # ---- explore

  def test_explore_lets_the_model_call_a_tool_and_returns_its_note_with_the_tokens_of_both_requests
    received = []
    handler = ->(request) { answered_tool?(request) ? gemini_text("looked at orders", input: 20, output: 7) : gemini_tool_call("slowest_endpoints", { "limit" => 2 }, input: 10, output: 5) }
    with_server(handler) do |server|
      exploration = client(server).explore(system: "be careful", task: "why slow?", tools: [ model_tool(received) ], max_rounds: 4, max_tool_calls: 5)

      assert_equal [ { limit: 2 } ], received
      assert_equal "looked at orders", exploration.text
      assert_equal [ 30, 12 ], [ exploration.usage.input_tokens, exploration.usage.output_tokens ]
      assert_equal 2, server.requests.size
    end
  end

  def test_the_request_carries_the_tools_the_system_prompt_and_the_output_cap_and_the_key_only_in_a_header
    with_server(->(_request) { gemini_text("done") }) do |server|
      client(server).explore(system: "be careful", task: "why slow?", tools: [ model_tool([]) ], max_rounds: 4, max_tool_calls: 5)

      request = only(server.requests)
      body = request.json
      declaration = body.dig("tools", 0, "functionDeclarations", 0)
      assert_equal "slowest_endpoints", declaration["name"]
      assert_includes declaration.to_json, "how many"
      assert_equal "be careful", body.dig("systemInstruction", "parts", 0, "text")
      assert_equal 777, body.dig("generationConfig", "maxOutputTokens")
      assert_equal API_KEY, request.headers["x-goog-api-key"]
      refute_includes request.target, API_KEY
      refute_includes request.body, API_KEY
    end
  end

  def test_running_out_of_tool_rounds_ends_the_exploring_without_failing
    received = []
    with_server(->(_request) { gemini_tool_call("slowest_endpoints", {}) }) do |server|
      exploration = client(server).explore(system: "s", task: "t", tools: [ model_tool(received) ], max_rounds: 2, max_tool_calls: 10)

      assert_kind_of Investigation::Exploration, exploration
      assert_operator received.size, :<=, 3
      assert_operator server.requests.size, :<=, 4
    end
  end

  # ---- conclude

  def test_conclude_sends_no_tools_and_asks_for_json_matching_the_schema
    with_server(->(_request) { gemini_text(JSON.generate(summary: "ok", hypotheses: [], could_not_check: [])) }) do |server|
      conclusion = client(server).conclude(system: "s", prompt: "conclude", schema: Investigation::Verifier::SCHEMA)

      body = only(server.requests).json
      refute body.key?("tools")
      assert_equal "application/json", body.dig("generationConfig", "responseMimeType")
      assert_equal Investigation::Verifier::SCHEMA.keys.sort, body.dig("generationConfig", "responseJsonSchema").keys.sort
      assert_equal "ok", JSON.parse(conclusion.text)["summary"]
      assert_equal 15, conclusion.usage.total
    end
  end

  # ---- failures

  def test_a_provider_error_becomes_a_provider_error_and_never_carries_the_key
    handler = ->(request) { json_response({ error: { code: 401, message: "API key #{request.headers['x-goog-api-key']} is not valid", status: "UNAUTHENTICATED" } }, status: 401) }
    with_server(handler) do |server|
      error = assert_raises(Investigation::ProviderError) { client(server).conclude(system: "s", prompt: "p", schema: Investigation::Verifier::SCHEMA) }

      refute_includes error.message, API_KEY
      assert_includes error.message, "[key]"
    end
  end

  def test_a_rate_limit_is_a_provider_error_naming_it
    with_server(->(_request) { json_response({ error: { code: 429, message: "quota exceeded", status: "RESOURCE_EXHAUSTED" } }, status: 429) }) do |server|
      error = assert_raises(Investigation::ProviderError) { client(server).explore(system: "s", task: "t", tools: [], max_rounds: 2, max_tool_calls: 2) }

      assert_includes error.message, "quota exceeded"
    end
  end

  def test_an_unreachable_provider_is_a_provider_error
    server = FakeHttpServer.new
    url = server.url
    server.stop
    unreachable = Investigation::Settings.new(provider: "gemini", model: "m", api_key_env: "K", api_base: "#{url}/v1beta", allowed_services: [ "shop" ], max_tool_calls: 1, max_rounds: 1, max_total_tokens: 1, max_output_tokens: 10, timeout: 2)

    assert_raises(Investigation::ProviderError) { Client.new(settings: unreachable, api_key: API_KEY, logger: Logger.new(File::NULL)).conclude(system: "s", prompt: "p", schema: {}) }
  end

  def test_a_provider_the_gem_does_not_know_is_refused_up_front
    with_server do |server|
      error = assert_raises(Investigation::ProviderError) { client(server, provider: "nonesuch") }

      assert_includes error.message, "nonesuch"
    end
  end

  # ---- containment

  def test_the_global_configuration_of_the_gem_is_left_alone
    with_server(->(_request) { gemini_text("done") }) do |server|
      client(server).explore(system: "s", task: "t", tools: [], max_rounds: 1, max_tool_calls: 1)

      assert_nil RubyLLM.config.gemini_api_key
    end
  end

  def test_nothing_is_printed_to_standard_output
    with_server(->(_request) { gemini_text("done") }) do |server|
      out, = capture_io { client(server).explore(system: "s", task: "t", tools: [], max_rounds: 1, max_tool_calls: 1) }

      assert_equal "", out
    end
  end
end
