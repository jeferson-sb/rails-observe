require "test_helper"

class Rails::Observe::SetupTest < ActiveSupport::TestCase
  class CapturingSubscriber
    attr_reader :events

    def initialize
      @events = []
    end

    def emit(event)
      @events << event
    end
  end

  def capture_events
    subscriber = CapturingSubscriber.new
    Rails.event.subscribe(subscriber)
    yield
    subscriber.events
  ensure
    Rails.event.unsubscribe(subscriber)
  end

  test "a server process announces its release with app.booted" do
    config = build_config(service_name: "shop", release: "a1b2c3", environment: "production")
    Rails.const_set(:Server, Class.new)

    events = begin
      capture_events { Rails::Observe::Setup.booted(config) }
    ensure
      Rails.send(:remove_const, :Server)
    end

    booted = events.sole
    assert_equal "app.booted", booted[:name]
    assert_equal [ "shop", "a1b2c3", "production", Rails::Observe::CONTRACT_VERSION ],
      booted[:payload].values_at(:service, :release, :environment, :contract_version)
    assert_equal Process.pid, booted[:payload][:pid]
  end

  test "a console or rake task does not announce a release" do
    events = capture_events { Rails::Observe::Setup.booted(build_config) }

    assert_empty events
  end

  test "opentelemetry setup does nothing without an OTLP endpoint" do
    original = ENV.delete("OTEL_EXPORTER_OTLP_ENDPOINT")

    assert_nil Rails::Observe::Setup.opentelemetry(build_config)
  ensure
    ENV["OTEL_EXPORTER_OTLP_ENDPOINT"] = original if original
  end

  test "opentelemetry setup does nothing when turned off in the config" do
    original = ENV["OTEL_EXPORTER_OTLP_ENDPOINT"]
    ENV["OTEL_EXPORTER_OTLP_ENDPOINT"] = "http://localhost:4318"

    assert_nil Rails::Observe::Setup.opentelemetry(build_config(opentelemetry: false))
  ensure
    original ? ENV["OTEL_EXPORTER_OTLP_ENDPOINT"] = original : ENV.delete("OTEL_EXPORTER_OTLP_ENDPOINT")
  end
end
