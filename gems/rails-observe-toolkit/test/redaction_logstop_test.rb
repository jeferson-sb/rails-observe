require "test_helper"
require "rails_observe/toolkit/cli"

# The optional Logstop pass in the toolkit's policy. Logstop is not a dependency, so a stand-in with the same `scrub` signature (and a few
# of the real patterns) is used; the real gem is checked separately.
class RedactionLogstopTest < Minitest::Test
  Policy = RailsObserve::Toolkit::Redaction::Policy
  Config = RailsObserve::Toolkit::Cli::Config
  Usage = RailsObserve::Toolkit::Cli::UsageError

  SSN = /\b\d{3}[\s+-]\d{2}[\s+-]\d{4}\b/
  PHONE = /\b\(?\d{3}\)?[\s+.-]\d{3}[\s+.-]\d{4}\b/
  IP = /\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b/

  def with_logstop
    calls = []
    stand_in = Module.new do
      define_singleton_method(:scrub) do |message, **options|
        calls << options
        result = message.to_s.dup
        result.gsub!(SSN, "[FILTERED]") unless options[:ssn] == false
        result.gsub!(PHONE, "[FILTERED]") unless options[:phone] == false
        result.gsub!(IP, "[FILTERED]") if options[:ip]
        result
      end
    end
    Object.const_set(:Logstop, stand_in)
    yield calls
  ensure
    Object.send(:remove_const, :Logstop) if Object.const_defined?(:Logstop)
  end

  def test_it_is_off_by_default
    with_logstop do |calls|
      assert_equal "ssn 123-45-6789", Policy.new.text("ssn 123-45-6789")
      assert_empty calls
    end
  end

  def test_when_on_it_hides_what_logstop_finds_with_our_mask_and_our_rules_keep_theirs
    with_logstop do
      text = Policy.new(logstop: true).text("ana@example.com password=hunter2 ssn 123-45-6789 call 555-123-4567")

      assert_equal "[email] password=[redacted] ssn [redacted] call [redacted]", text
    end
  end

  def test_the_switches_are_passed_on_and_it_applies_to_structures_and_reports
    with_logstop do |calls|
      policy = Policy.new(logstop: { ip: true, phone: false })

      assert_equal({ note: "from [redacted], call 555-123-4567" }, policy.value({ note: "from 10.0.0.1, call 555-123-4567" }))
      assert_includes calls, { ip: true, phone: false }
    end
  end

  def test_redacting_twice_changes_nothing_more
    with_logstop do
      policy = Policy.new(logstop: true)
      once = policy.text("ssn 123-45-6789")

      assert_equal once, policy.text(once)
    end
  end

  def test_an_unknown_switch_is_refused_and_a_missing_gem_is_a_dependency_error_naming_the_fix
    assert_raises(ArgumentError) { with_logstop { Policy.new(logstop: { phones: true }) } }
    error = assert_raises(Toolkit::DependencyMissing) { Policy.new(logstop: true) }

    assert_includes error.message, "gem install logstop"
  end

  # ---- settings

  def config(redaction)
    Config.new({ "service" => "shop", "redaction" => redaction }, env: {})
  end

  def test_the_setting_can_be_true_or_a_mapping_of_switches
    with_logstop do
      assert_equal "[redacted]", config({ "logstop" => true }).redaction_policy.text("123-45-6789")
      assert_equal "from [redacted]", config({ "logstop" => { "ip" => true } }).redaction_policy.text("from 10.0.0.1")
    end
  end

  def test_false_or_missing_means_off_and_needs_no_gem
    assert_equal "123-45-6789", config({ "logstop" => false }).redaction_policy.text("123-45-6789")
    assert_equal "123-45-6789", config({}).redaction_policy.text("123-45-6789")
  end

  def test_invalid_settings_are_usage_errors
    [ "yes", 1, [ "ip" ], { "phones" => true }, { "ip" => "yes" }, { "scrubber" => true } ].each do |bad|
      assert_raises(Usage, "expected #{bad.inspect} to be refused") { config({ "logstop" => bad }) }
    end
  end

  def test_turning_it_on_without_the_gem_fails_the_command_with_a_one_line_message
    out = StringIO.new
    err = StringIO.new
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, Config::FILENAME), "service: shop\nredaction:\n  logstop: true\n")
      status = RailsObserve::Toolkit::Cli::App.new(env: {}, out: out, err: err, cwd: dir).run([ "deploys" ])

      assert_equal 2, status
      assert_includes err.string, "gem install logstop"
    end
  end
end
