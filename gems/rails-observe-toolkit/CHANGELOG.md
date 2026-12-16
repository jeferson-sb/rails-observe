# Changelog

All notable changes to `rails-observe-toolkit` are listed here, newest first. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and versions follow [Semantic Versioning](https://semver.org/),
with one caveat: while the version is `0.x` the CLI output, the MCP tool schemas and the settings file may change in any
release, and every such change is listed here.

## Unreleased

- **`deploy-diff` no longer compares endpoints with too little traffic.** An endpoint needs at least 10 requests per step (median over
  the steps where the release served it) in both releases, or it is skipped and named in the report's limits, with the numbers. Before,
  two releases of identical code were reported as a "2.5x latency improvement" on an endpoint with about 3 requests a step. Findings now
  carry `before_requests_per_step` and `after_requests_per_step`, and cite the throughput series. Tune it with `--min-requests-per-step`.
  Backends that give no request rate are compared as before.

## 0.1.0 (alpha)

The first public release.

- Read-only transport: GET-only, allowlisted, bounded requests, a call budget and an optional audit log (ADR 0009).
- Adapters for Tempo (traces), Prometheus (metrics, deploys), Loki (logs) and Sentry (errors). The Sentry adapter has only been
  run against a fake server, not a real account (ADR 0020).
- Analyzers: slowest endpoints, deploy diff, self time, repeated queries and an exception explainer that reads the failing code
  from a local checkout and takes its exceptions from traces, logs or Sentry.
- `rails-observe` CLI: one command per analyzer, plus `doctor`, `investigate`, `feedback` and `incidents`.
- `rails-observe mcp`: the analyzers as six read-only tools for an MCP client.
- Redaction over every output, honoring the app's `filter_parameters`, with an optional extra pass through the Logstop gem
  (ADR 0017).
- `investigate`: a model explores with the read-only tools and concludes with ranked hypotheses that cite their evidence,
  through `ruby_llm` (any provider it supports; tested with Gemini). Incident memory in SQLite recalls repeats (ADR 0018).
