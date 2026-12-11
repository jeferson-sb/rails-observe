#!/usr/bin/env ruby
# Scores what a model concludes (`rails-observe investigate`) against a run recorded by bin/eval. It calls a real model
# provider, so it needs the key named in the settings, and it sends the example app's findings to that provider.
#
#   ruby -Ilib -Ievals/lib evals/investigate.rb path/to/manifest.json [results.json]
#
# Run from the example app's directory (or set RAILS_OBSERVE_CONFIG) so its .rails-observe.yml supplies the backends and the llm
# settings. EVAL_SCENARIOS="coupon_crash control" runs only those (a free tier allows few requests). Memory is a throwaway file. Exit status: 0 all passed, 1 a check failed, 2 some check could not be decided.
require "rails_observe/evals"
require "rails_observe/toolkit/cli"
require "rails_observe/toolkit/mcp"
require "tmpdir"

manifest_path, results_path = ARGV
abort "usage: investigate.rb MANIFEST.json [RESULTS.json]" unless manifest_path

toolkit = RailsObserve::Toolkit
manifest = begin
  RailsObserve::Evals::Manifest.load(manifest_path)
rescue RailsObserve::Evals::InvalidManifest => error
  abort error.message
end

config = toolkit::Cli::Config.load(path: ENV["RAILS_OBSERVE_CONFIG"], env: ENV)
abort "the settings have no llm section" unless config.llm
toolkit::Investigation::Investigator.check_allowed!(config.llm, manifest.service)

Dir.mktmpdir("rails-observe-eval-memory") do |dir|
  store = toolkit::Memory::Store.open(path: File.join(dir, "memory.sqlite3"), policy: config.redaction_policy)
  # Fresh backends (and so a fresh call budget) for every investigation, as a real command run would have.
  fresh_backends = -> { toolkit::Cli::Backends.new(config: config, budget: toolkit::Transport::CallBudget.new(max_calls: config.max_calls), audit_log: toolkit::Transport::AuditLog.null) }
  investigate = lambda do |question:, window:, service:|
    backends = fresh_backends.call
    investigator = toolkit::Investigation::Investigator.new(config: config, backends: backends, now: Time.now, llm: backends.llm, store: store)
    investigator.call(question: question, window: window, service: service)
  end
  confirm = ->(incident_id) { store.give_feedback(incident_id, verdict: "confirmed", cause: "confirmed by the eval, standing in for a person") }

  runner = begin
    RailsObserve::Evals::DiagnosisRunner.new(manifest: manifest, investigate: investigate, confirm: confirm, only: ENV["EVAL_SCENARIOS"]&.split)
  rescue RailsObserve::Evals::InvalidManifest => error
    abort error.message # for example a run older than the 6 hours an analysis window may span
  end
  scorecard = RailsObserve::Evals::Scorecard.new(runner.call)
  puts scorecard
  File.write(results_path, JSON.pretty_generate(scorecard.to_h)) if results_path
  store.close
  exit scorecard.exit_code
end
