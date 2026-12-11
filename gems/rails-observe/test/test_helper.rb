require "active_support"
require "active_support/test_case"
require "minitest/autorun"
require "rails/observe"

module ConfigFactory
  # Explicit values for everything, so unit tests never depend on a running Rails app.
  def build_config(**overrides)
    Rails::Observe::Configuration.new.tap do |config|
      { service_name: "shop", release: "abc123", environment: "test", source_root: "/rails" }.merge(overrides).each do |key, value|
        config.public_send("#{key}=", value)
      end
    end
  end
end

class ActiveSupport::TestCase
  include ConfigFactory
end
