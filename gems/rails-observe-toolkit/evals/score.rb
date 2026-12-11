#!/usr/bin/env ruby
# Scores the analyzers against a run recorded by bin/eval.
#
#   TEMPO_URL=... PROMETHEUS_URL=... [LOKI_URL=...] ruby -Ilib -Ievals/lib evals/score.rb path/to/manifest.json [results.json]
#
# Exit status: 0 all checks passed, 1 a check failed, 2 some check could not be decided (no data).
require "rails_observe/evals"

manifest_path, results_path = ARGV
abort "usage: score.rb MANIFEST.json [RESULTS.json]" unless manifest_path

begin
  manifest = RailsObserve::Evals::Manifest.load(manifest_path)
rescue RailsObserve::Evals::InvalidManifest => error
  abort error.message
end

toolkit = RailsObserve::Toolkit
source = ENV["SOURCE_ROOT"] && toolkit::Source::Checkout.new(root: ENV["SOURCE_ROOT"])
logs = ENV["LOKI_URL"] && toolkit::Adapters::Loki.new(toolkit::Loki::Client.build(url: ENV["LOKI_URL"]))
runner = begin
  RailsObserve::Evals::Runner.new(
    manifest: manifest,
    metrics: toolkit::Adapters::Prometheus.new(toolkit::Prometheus::Client.build(url: ENV.fetch("PROMETHEUS_URL"))),
    traces: toolkit::Adapters::Tempo.new(toolkit::Tempo::Client.build(url: ENV.fetch("TEMPO_URL"))),
    logs: logs, source: source
  )
rescue RailsObserve::Evals::InvalidManifest => error
  abort error.message
end
scorecard = RailsObserve::Evals::Scorecard.new(runner.call)

puts scorecard
File.write(results_path, JSON.pretty_generate(scorecard.to_h)) if results_path
exit scorecard.exit_code
