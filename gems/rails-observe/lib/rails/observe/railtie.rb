module Rails
  module Observe
    class Railtie < Rails::Railtie
      config.rails_observe = Configuration.new

      # After the app's own initializers (so config.rails_observe is final) but before the
      # middleware stack is built (OpenTelemetry's Rack instrumentation adds middleware).
      initializer "rails_observe.telemetry", after: :load_config_initializers do |app|
        observe = app.config.rails_observe
        Setup.opentelemetry(observe)
        Setup.events(observe, app)
      end

      config.after_initialize do |app|
        Setup.booted(app.config.rails_observe)
      end
    end
  end
end
