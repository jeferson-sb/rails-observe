require_relative "lib/rails/observe/version"

Gem::Specification.new do |spec|
  spec.name = "rails-observe"
  spec.version = Rails::Observe::VERSION
  spec.authors = [ "rails-observe contributors" ]
  spec.summary = "Telemetry enrichment for Rails apps: release tags, SQL spans, structured events and exception context."
  spec.description = "The in-app half of rails-observe. Tags every span and event with the running release, " \
    "emits structured JSON events, and classifies exception stack frames, so the rails-observe toolkit " \
    "can find and explain problems from telemetry alone."
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"

  spec.files = Dir["lib/**/*", "README.md", "CONTRACT.md"]

  spec.add_dependency "railties", ">= 8.1"
  spec.add_dependency "opentelemetry-sdk", ">= 1.8"
  spec.add_dependency "opentelemetry-exporter-otlp", ">= 0.29"
  spec.add_dependency "opentelemetry-instrumentation-all", ">= 0.70"
end
