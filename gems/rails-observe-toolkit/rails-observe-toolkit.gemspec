require_relative "lib/rails_observe/toolkit/version"

Gem::Specification.new do |spec|
  spec.name = "rails-observe-toolkit"
  spec.version = RailsObserve::Toolkit::VERSION
  spec.authors = [ "rails-observe contributors" ]
  spec.summary = "Read-only access to Tempo and Prometheus (and later other backends) for rails-observe."
  spec.description = "The out-of-process half of rails-observe: backend transport with read-only guarantees, " \
    "adapters, analyzers, incident memory, a CLI and an MCP server. It runs outside the Rails app and " \
    "has no dependency on Rails."
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"

  spec.files = Dir["lib/**/*", "exe/*", "README.md"]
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
