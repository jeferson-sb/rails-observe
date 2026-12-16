require_relative "lib/rails_observe/toolkit/version"

Gem::Specification.new do |spec|
  spec.name = "rails-observe-toolkit"
  spec.version = RailsObserve::Toolkit::VERSION
  spec.authors = [ "Jeferson Brito" ]
  spec.summary = "Alpha: read-only CLI and MCP server that lets AI agents triage a Rails app from its traces, metrics, logs and errors."
  spec.description = "The out-of-process half of rails-observe, an alpha release. It reads an app's telemetry from Tempo, " \
    "Prometheus, Loki and Sentry through GET-only, allowlisted requests, and never changes anything in them. " \
    "It ships analyzers (slow endpoints, deploy diffs, repeated queries, exception explainer), a CLI, an MCP server " \
    "for AI agents, redaction over every output, and an investigation loop with incident memory. " \
    "It runs outside the Rails app and has no dependency on Rails."
  spec.homepage = "https://github.com/jeferson-sb/rails-observe"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => "#{spec.homepage}/tree/main/gems/rails-observe-toolkit",
    "changelog_uri" => "#{spec.homepage}/blob/main/gems/rails-observe-toolkit/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "documentation_uri" => "#{spec.homepage}/blob/main/gems/rails-observe-toolkit/README.md",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*", "exe/*", "README.md", "CHANGELOG.md", "LICENSE"].select { |path| File.file?(path) }
  spec.bindir = "exe"
  spec.executables = [ "rails-observe" ]

  # The MCP server is the only thing that needs a gem. It is pinned to the 1.13 line and used only through
  # RailsObserve::Toolkit::Mcp (ADR 0015), so it can be replaced.
  spec.add_dependency "mcp", "~> 1.13.1"

  # `investigate` needs a model provider library and a store for incident memory (ADR 0018). Both are loaded only by
  # the files that use them (investigation/llm/ruby_llm_client.rb and memory/store.rb), so every other command runs without them.
  spec.add_dependency "ruby_llm", "~> 2.2.3"
  spec.add_dependency "sqlite3", "~> 2.10"
end
