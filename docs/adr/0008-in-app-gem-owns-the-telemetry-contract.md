# 0008. The in-app gem owns the telemetry contract

Date: 2026-12-10
Status: Proposed

## Context

The toolkit (ADR 0001) reads the app's telemetry from outside, so it depends on exactly what the
app emits: attribute names, event names and fields. In Phase 0 that code lived in the example
app (SQL spans, JSON events, request context), where nothing versioned or documented it.
Phase 1 had to decide where it lives, how the running release is known, how a deploy is
marked, and how exceptions are described.

## Decision

- **One owner.** The `rails-observe` gem contains the OpenTelemetry setup, SQL spans, JSON event
  subscriber, request-context middleware and exception reporter. Its `CONTRACT.md` is the
  specification, with a `CONTRACT_VERSION` (also sent as the `rails_observe.contract_version`
  resource attribute and in `app.booted`). The example app only configures it.
- **The release comes from the environment.** In order: `RAILS_OBSERVE_RELEASE`, `GIT_SHA`,
  `KAMAL_VERSION` (Kamal sets it to the deployed git SHA), `SOURCE_VERSION`, a `REVISION` file, then
  `git rev-parse HEAD`, else `unknown`. Production containers have no `.git`, so the environment is
  the dependable source.
- **Deploys are derived, not announced.** A running process cannot know a deploy happened; it only knows
  it booted with release X. The gem emits `app.booted` from server processes only, and the toolkit's
  `deploys` capability treats the first appearance of each `service.version` as a deploy. This replaces
  the `deploy.*` events in the earlier plan. Tempo's span metrics get a `service_version` label so
  releases can be compared in Prometheus.
- **Exceptions through `Rails.error`.** Rails already reports unhandled request errors, job errors and
  manual reports there. The gem subscribes, emits `exception.reported` and marks the span with the same
  facts: classified frames (`app`, `gem`, `ruby`), a top frame, and a fingerprint of class plus top frame
  path and label, without the line number.
- **OpenTelemetry is configured by the gem** after the app's initializers and before the middleware stack is
  built, when an OTLP endpoint is set. It can be switched off (`config.rails_observe.opentelemetry = false`)
  for apps that configure the SDK themselves.
- **Distribution for the PoC:** a `path:` gem. Docker builds use the monorepo root as context so the gem
  is copied in; this applies to the dev image, the production image and Kamal (`builder.context`).

## Alternatives considered

- **A deploy marker pushed by the deploy tool** (a Kamal hook calling a Grafana annotation API). Gives an exact
  deploy time, but needs network access and credentials in the deploy path, and covers one backend. The
  first-seen version works with any backend and during rolling deploys.
- **Reading the release from git at runtime only.** Fails in production images without `.git`.
- **Leaving the code in the app.** No versioned contract and every app would copy it.
- **Patching Rails' built-in `request_completed` event to add the exception.** It is Rails-owned; the
  `exception.reported` event shares `request_id` and `trace_id` with it, so the two join without patching.

## Consequences

- During a rolling deploy two releases emit at once; analyzers compare by release, not by time window alone.
- A boot event only marks when a release started serving, not when the deploy command ran.
- The gem depends on the OpenTelemetry gems (a heavy tree) even for apps that only want events.
- Exception messages and event payloads were not redacted at first; [ADR 0017](0017-redaction.md) added it.
- The gem is not published, so the Docker contexts and the `path:` source are PoC scaffolding that must
  change before anyone else adopts it.
