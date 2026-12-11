require "test_helper"

class Rails::Observe::ConfigurationTest < ActiveSupport::TestCase
  test "defaults are safe: OpenTelemetry on, no event output, health check untraced" do
    config = Rails::Observe::Configuration.new

    assert config.opentelemetry
    assert_nil config.event_destination
    assert_not config.replace_text_logs
    assert_equal [ "/up" ], config.untraced_endpoints
    assert_equal 25, config.max_frames
  end

  test "explicit values win over detection" do
    config = build_config(service_name: "shop", release: "r1", environment: "staging", source_root: "/app")

    assert_equal [ "shop", "r1", "staging", "/app" ], [ config.service_name, config.release, config.environment, config.source_root ]
  end

  test "redaction defaults hide emails and use the app's filter parameters" do
    config = build_config.tap { |settings| settings.filter_parameters = [ :passw, "ssn", /card_\w+/, ->(_k, _v) { } ] }

    assert config.redaction.emails
    assert config.redaction.use_filter_parameters
    assert config.redactor.sensitive_key?("user_password")
    assert config.redactor.sensitive_key?("SSN")
    assert config.redactor.sensitive_key?("card_number")
    assert_not config.redactor.sensitive_key?("plan")
  end

  test "extra redaction keys are added to the filter parameters, and filter parameters can be ignored" do
    config = build_config.tap do |settings|
      settings.filter_parameters = [ :email ]
      settings.redaction.keys << "cpf"
    end
    ignoring = build_config.tap do |settings|
      settings.filter_parameters = [ :email ]
      settings.redaction.use_filter_parameters = false
    end

    assert config.redactor.sensitive_key?("email")
    assert config.redactor.sensitive_key?("cpf")
    assert_not ignoring.redactor.sensitive_key?("email")
    assert ignoring.redactor.sensitive_key?("password") # the built-in fragments always apply
  end

  test "the redactor is built once, after the settings are final" do
    config = build_config

    assert_same config.redactor, config.redactor
  end

  test "the service name falls back to OTEL_SERVICE_NAME" do
    original = ENV["OTEL_SERVICE_NAME"]
    ENV["OTEL_SERVICE_NAME"] = "from-env"

    assert_equal "from-env", Rails::Observe::Configuration.new.service_name
  ensure
    ENV["OTEL_SERVICE_NAME"] = original
  end
end
