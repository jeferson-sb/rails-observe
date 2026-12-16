require_relative "lib/rails_observe/version"

Gem::Specification.new do |spec|
  spec.name = "rails-observe"
  spec.version = RailsObserve::VERSION
  spec.authors = [ "Jeferson Brito" ]
  spec.summary = "Alpha: makes a Rails app's telemetry explain itself: release tags, SQL spans, structured JSON events and exception context."
  spec.description = "The in-app half of rails-observe, an alpha release. It tags every span and event with the running release, " \
    "turns each SQL statement into a masked span, writes structured JSON events, classifies exception stack frames, " \
    "and redacts all of it before it leaves the app, so the rails-observe-toolkit gem can find and explain problems " \
    "from telemetry alone. It only emits telemetry: it never queries a backend and holds no credentials for one."
  spec.homepage = "https://github.com/jeferson-sb/rails-observe"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => "#{spec.homepage}/tree/main/gems/rails-observe",
    "changelog_uri" => "#{spec.homepage}/blob/main/gems/rails-observe/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "documentation_uri" => "#{spec.homepage}/blob/main/gems/rails-observe/README.md",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*", "README.md", "CONTRACT.md", "CHANGELOG.md", "LICENSE"].select { |path| File.file?(path) }

  spec.add_dependency "railties", "~> 8.1"
  spec.add_dependency "opentelemetry-sdk", "~> 1.8"
  spec.add_dependency "opentelemetry-exporter-otlp", "~> 0.29"
  spec.add_dependency "opentelemetry-instrumentation-all", "~> 0.70"
end
