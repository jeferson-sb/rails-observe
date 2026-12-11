require "test_helper"

# The optional Logstop pass. The gem is not a dependency, so these tests use a stand-in with the same `scrub` signature that applies a
# few of its real patterns (SSN, US phone, IPv4 when asked) and records the options it was given; the real gem is checked separately.
class RedactorLogstopTest < Minitest::Test
  Redactor = Rails::Observe::Redactor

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

  def test_it_is_off_by_default_and_leaves_what_logstop_would_catch
    with_logstop do |calls|
      assert_equal "ssn 123-45-6789", Redactor.new.text("ssn 123-45-6789")
      assert_empty calls
    end
  end

  def test_when_on_it_hides_what_logstop_finds_with_our_mask_not_its_own
    with_logstop do
      redactor = Redactor.new(logstop: true)

      assert_equal "ssn [redacted], call [redacted]", redactor.text("ssn 123-45-6789, call 555-123-4567")
    end
  end

  def test_our_rules_still_run_first_and_keep_their_own_masks
    with_logstop do
      text = Redactor.new(logstop: true).text("ana@example.com password=hunter2 ssn 123-45-6789")

      assert_equal "[email] password=[redacted] ssn [redacted]", text
    end
  end

  def test_the_switches_are_passed_on_to_logstop
    with_logstop do |calls|
      redactor = Redactor.new(logstop: { ip: true, phone: false })

      assert_equal "from [redacted], call 555-123-4567", redactor.text("from 10.0.0.1, call 555-123-4567")
      assert_equal [ { ip: true, phone: false } ], calls
    end
  end

  def test_redacting_twice_changes_nothing_more
    with_logstop do
      redactor = Redactor.new(logstop: true)
      once = redactor.text("ssn 123-45-6789 and ana@example.com")

      assert_equal once, redactor.text(once)
    end
  end

  def test_it_applies_inside_structures_and_span_attributes_too
    with_logstop do
      redactor = Redactor.new(logstop: true)

      assert_equal({ note: "ssn [redacted]", n: 1 }, redactor.value({ note: "ssn 123-45-6789", n: 1 }))
      assert_equal({ "note" => "[redacted]" }, redactor.attributes({ "note" => "123-45-6789" }))
    end
  end

  def test_an_option_that_logstop_does_not_have_is_refused_and_a_custom_scrubber_is_not_accepted
    with_logstop do
      error = assert_raises(ArgumentError) { Redactor.new(logstop: { phones: true }) }
      assert_includes error.message, "phones"
      assert_raises(ArgumentError) { Redactor.new(logstop: { scrubber: ->(text) { text } }) }
    end
  end

  def test_turning_it_on_without_the_gem_installed_fails_loudly_and_says_what_to_add
    error = assert_raises(ArgumentError) { Redactor.new(logstop: true) }

    assert_includes error.message, "logstop gem is not installed"
    assert_includes error.message, 'gem "logstop"'
  end

  def test_a_scrub_that_times_out_hides_the_whole_text_like_any_other_pattern
    stand_in = Module.new { define_singleton_method(:scrub) { |_message, **| raise Regexp::TimeoutError, "too slow" } }
    Object.const_set(:Logstop, stand_in)

    assert_equal "[redacted]", Redactor.new(logstop: true).text("anything")
  ensure
    Object.send(:remove_const, :Logstop) if Object.const_defined?(:Logstop)
  end

  def test_the_app_setting_reaches_the_redactor
    with_logstop do
      config = Rails::Observe::Configuration.new
      config.redaction.logstop = true

      assert_equal "[redacted]", config.redactor.text("123-45-6789")
    end
  end
end
