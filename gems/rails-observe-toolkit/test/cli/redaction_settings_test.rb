require "test_helper"
require "rails_observe/toolkit/cli"

class RedactionSettingsTest < Minitest::Test
  Config = RailsObserve::Toolkit::Cli::Config
  Usage = RailsObserve::Toolkit::Cli::UsageError

  def config(redaction = :absent)
    data = { "service" => "shop" }
    data["redaction"] = redaction unless redaction == :absent
    Config.new(data, env: {})
  end

  def test_redaction_is_on_by_default_without_any_settings
    policy = config.redaction_policy

    assert_equal "Email [email] taken, token=[redacted]", policy.text("Email ana@example.com taken, token=abc")
  end

  def test_keys_patterns_and_emails_are_read_from_the_settings
    policy = config({ "keys" => [ "cpf" ], "patterns" => [ '\b\d{3}\.\d{3}\.\d{3}-\d{2}\b' ], "emails" => false }).redaction_policy

    assert_equal "cpf=[redacted] doc [redacted] ana@example.com", policy.text("cpf=1 doc 123.456.789-00 ana@example.com")
  end

  def test_an_empty_section_means_the_defaults
    assert_equal "[email]", config({}).redaction_policy.text("ana@example.com")
  end

  def test_an_invalid_regular_expression_is_a_usage_error_naming_it
    error = assert_raises(Usage) { config({ "patterns" => [ "(unclosed" ] }) }

    assert_includes error.message, "redaction.patterns"
    assert_includes error.message, "(unclosed"
  end

  def test_wrong_types_are_refused
    [
      { "keys" => "cpf" }, { "keys" => [ 1 ] }, { "patterns" => { "a" => "b" } }, { "patterns" => [ nil ] },
      { "emails" => "no" }, { "emails" => nil }
    ].each { |settings| assert_raises(Usage, "expected #{settings.inspect} to be refused") { config(settings) } }
  end

  def test_unknown_keys_are_refused_and_the_known_ones_listed
    error = assert_raises(Usage) { config({ "key" => [ "cpf" ] }) }

    assert_includes error.message, "redaction"
    assert_includes error.message, "keys, patterns, emails"
  end

  def test_a_section_that_is_not_a_mapping_is_refused
    assert_raises(Usage) { config([ "cpf" ]) }
  end

  def test_a_very_long_pattern_is_refused
    assert_raises(Usage) { config({ "patterns" => [ "a" * 501 ] }) }
  end
end
