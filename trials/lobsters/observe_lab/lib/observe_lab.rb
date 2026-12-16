require "rails/railtie"

# Sets rails-observe's options from the environment, before the gem configures itself, so the app under test needs no edits.
class ObserveLab < Rails::Railtie
  initializer "observe_lab.settings", before: "rails_observe.telemetry" do |app|
    observe = app.config.rails_observe
    observe.event_destination = ENV["OBSERVE_EVENTS"].presence
    observe.release = ENV["OBSERVE_RELEASE"] if ENV["OBSERVE_RELEASE"].present?
    observe.source_root = Pathname(ENV["OBSERVE_SOURCE_ROOT"]) if ENV["OBSERVE_SOURCE_ROOT"].present?
  end
end
