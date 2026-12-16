# 0023. Publishing the in-app gem to rubygems.org

Date: 2026-12-16
Status: Proposed

## Context

ADR 0021 published the toolkit and held the in-app `rails-observe` gem back for two reasons: its namespace, settled in ADR 0022, and
the fact that it had only run in the example app. This gem is the one that goes inside someone's production app, so what it
promises matters more than for the toolkit: it adds OpenTelemetry to their process, rewrites their request logging if asked, and
redacts what it sends.

## Decision

The gem is prepared for release and published only when the owner says so (it was published as 0.1.0 on 2026-12-16, after the owner registered the trusted publisher). What is in place:

- **Same rules as the toolkit.** A plain `0.1.0`, called an alpha in the summary, description, README and changelog; SemVer with the
  `0.x` caveat; MIT license; a named author with no email; MFA required; trusted publishing from a tag. The tag is
  `rails-observe-v<version>` and the workflow is `release-rails-observe.yml`; the two tag patterns cannot match each other.
- **Dependency constraints are pessimistic (`~>`).** `railties ~> 8.1`, `opentelemetry-sdk ~> 1.8`, `opentelemetry-exporter-otlp ~> 0.29`
  and `opentelemetry-instrumentation-all ~> 0.70`. An open-ended `>=` lets a future major version in unseen, which is the wrong default
  for code that runs inside other people's apps; rubygems warns about it too. The OpenTelemetry gems below 1.0 can break in a minor
  release, so a `~>` on them bounds the risk without freezing apps on one version.
- **The telemetry contract is versioned apart from the gem.** `CONTRACT_VERSION` (1) changes only when what the app emits changes in
  a way the toolkit must know, and the changelog states which contract each release implements.
- **The package holds `lib`, the README, `CONTRACT.md`, the changelog and the license**, checked by a test as for the toolkit, which
  also checks that the file Bundler requires for the gem name (`lib/rails-observe.rb`) loads the library.
- **It was installed into a brand-new Rails 8.1 app before this was written**, from the built `.gem` in a clean container: it booted
  with no settings, took the service name from the app, and redacted an email in a reported error.

## Consequences

- Publishing was the owner's decision, and then two steps: register the pending trusted publisher for `rails-observe` and push the tag
  ([releasing](../releasing.md)).
- **Open before an adopter relies on it:** `opentelemetry-instrumentation-all` brings every OpenTelemetry instrumentation into the
  app, which is more than most apps need. Narrowing it to the instrumentations Rails uses is possible, but it changes what spans an app
  emits, so it is a decision for a later release, not for the first alpha.
- Only Rails 8.1 has been tried. `~> 8.1` admits 8.2 without a test, and a CI run against it would be the next safeguard.

## Alternatives considered

- **Publish it together with the toolkit.** Rejected in ADR 0021: the name was not settled and nobody had installed it into a fresh app.
- **Keep the open-ended `>=` constraints.** Fewer resolution conflicts for adopters, but a major release of Rails or OpenTelemetry could
  break a production app on its next `bundle update`.
- **Drop `opentelemetry-instrumentation-all` for a short list now.** Smaller footprint, but it silently changes the telemetry the toolkit
  was evaluated against, so it needs its own evals.
