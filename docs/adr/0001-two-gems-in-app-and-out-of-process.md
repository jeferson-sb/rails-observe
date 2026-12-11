# 0001. Two gems: an in-app gem and an out-of-process toolkit

Date: 2026-12-10
Status: Proposed

## Context

rails-observe should let AI agents use traces, metrics, logs and errors to triage and
pinpoint issues with the full context of a Rails app. That needs two different things:

1. Better telemetry at the source: release and git SHA on everything, deploy markers,
   exceptions that carry source context.
2. Querying backends (Tempo, Prometheus, Sentry, Datadog, ...) and reasoning over the results.

The second needs credentials for every observability backend. This is a proof of concept
built against `~/projects/ecommerce`, all in Ruby, with Docker for development so no local
Ruby is needed.

## Decision

A monorepo with two gems:

- **`rails-observe`** (in the Rails app): a Railtie that enriches telemetry. It sets
  `service.version` and `deployment.environment` from the release (the git SHA), emits an
  `app.booted` event that marks each release starting (see ADR 0008), and attaches
  source-location context to exceptions. It never queries backends and holds
  no backend credentials.
- **`rails-observe-toolkit`** (outside the app): backend adapters, analyzers, incident
  memory, the `rails-observe` CLI and the MCP server. It runs on a developer machine, a CI
  job or a separate worker, never in the web process.

The toolkit reads the Rails app's source and git history from a checkout (path configured)
rather than from the running process.

## Alternatives considered

- **One gem inside the app doing everything.** Simplest to install, but it puts query tokens
  for every backend into the production web process, and ties investigation load and
  failures to the app being investigated.
- **Standalone service in another language.** Strong isolation, but loses direct reuse of
  Rails-aware code (inflection, filter_parameters, Railtie hooks) and the PoC is all Ruby.
- **Separate repos per gem.** Cleaner release story, but slows a PoC where both gems change
  together.

## Consequences

- Two install steps for users, and a versioned contract between the gems: the telemetry
  attributes and event names the toolkit relies on. That contract is documented in the
  in-app gem and covered by tests on both sides.
- The toolkit can't see runtime state that isn't in telemetry. If the analyzers need
  something, the in-app gem must emit it.
- Development happens in Docker; `ecommerce` consumes the in-app gem via a `path:` source
  with the monorepo mounted into the container.
