require "test_helper"
require "rails_observe/toolkit/cli"

class LlmSettingsTest < Minitest::Test
  Config = RailsObserve::Toolkit::Cli::Config
  Usage = RailsObserve::Toolkit::Cli::UsageError
  Defaults = RailsObserve::Toolkit::Investigation::Settings::DEFAULTS

  def config(llm = :absent, memory = :absent, env: {}, path: nil)
    data = { "service" => "shop" }
    data["llm"] = llm unless llm == :absent
    data["memory"] = memory unless memory == :absent
    Config.new(data, env: env, path: path)
  end

  def valid(**overrides)
    { "provider" => "gemini", "model" => "gemini-flash-latest", "api_key_env" => "GEMINI_API_KEY", "allowed_services" => [ "shop" ] }.merge(overrides.transform_keys(&:to_s))
  end

  def test_without_an_llm_section_nothing_can_be_sent_to_a_model
    assert_nil config.llm
    error = assert_raises(Usage) { config.llm_api_key }

    assert_includes error.message, "llm"
  end

  def test_reads_the_settings_with_defaults_for_the_limits
    settings = config(valid).llm

    assert_equal [ "gemini", "gemini-flash-latest", "GEMINI_API_KEY", [ "shop" ], nil ], [ settings.provider, settings.model, settings.api_key_env, settings.allowed_services, settings.api_base ]
    assert_equal Defaults, settings.to_h.slice(*Defaults.keys)
    assert settings.allows?("shop")
    refute settings.allows?("billing")
  end

  def test_limits_and_api_base_can_be_set
    settings = config(valid(max_tool_calls: 3, max_total_tokens: 5000, api_base: "https://proxy.example.com/v1beta")).llm

    assert_equal [ 3, 5000, "https://proxy.example.com/v1beta" ], [ settings.max_tool_calls, settings.max_total_tokens, settings.api_base ]
  end

  def test_the_key_is_read_from_the_named_environment_variable_and_only_when_asked
    ok = config(valid, env: { "GEMINI_API_KEY" => " abc " })

    assert_equal "abc", ok.llm_api_key
    assert_raises(Usage) { config(valid, env: {}).llm_api_key }
    assert_raises(Usage) { config(valid, env: { "GEMINI_API_KEY" => "  " }).llm_api_key }
    assert_equal "gemini", config(valid, env: {}).llm.provider
  end

  def test_the_missing_key_message_names_the_variable_and_never_a_value
    error = assert_raises(Usage) { config(valid, env: {}).llm_api_key }

    assert_includes error.message, "GEMINI_API_KEY"
  end

  def test_required_settings_are_required
    %w[provider model api_key_env allowed_services].each do |key|
      assert_raises(Usage, "expected a missing #{key} to be refused") { config(valid.except(key)) }
    end
  end

  def test_invalid_values_are_refused
    [
      { provider: "Gemini!" }, { provider: 3 }, { model: "has space" }, { model: "" }, { api_key_env: "not a name" }, { api_key_env: "1ABC" },
      { allowed_services: [] }, { allowed_services: "shop" }, { allowed_services: [ 1 ] }, { api_base: "ftp://x" }, { api_base: "not a url" },
      { max_tool_calls: 0 }, { max_rounds: -1 }, { timeout: "fast" }, { max_total_tokens: 1.5 }
    ].each { |bad| assert_raises(Usage, "expected #{bad.inspect} to be refused") { config(valid(**bad)) } }
  end

  def test_unknown_keys_are_refused_and_the_known_ones_listed
    error = assert_raises(Usage) { config(valid(api_key: "sk-123")) }

    assert_includes error.message, "api_key"
    assert_includes error.message, "api_key_env"
  end

  def test_a_section_that_is_not_a_mapping_is_refused
    assert_raises(Usage) { config([ "gemini" ]) }
  end

  def test_the_memory_path_defaults_next_to_the_settings_file
    assert_equal "/work/app/tmp/rails-observe-memory.sqlite3", config(path: "/work/app/.rails-observe.yml").memory_path
    assert_equal "/work/app/db/memory.sqlite3", config(:absent, { "path" => "db/memory.sqlite3" }, path: "/work/app/.rails-observe.yml").memory_path
  end

  def test_a_bad_memory_section_is_refused
    [ { "path" => "" }, { "path" => 3 }, { "file" => "x" }, [ "x" ] ].each { |bad| assert_raises(Usage) { config(:absent, bad) } }
  end
end
