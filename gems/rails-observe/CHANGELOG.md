# Changelog

All notable changes to the `rails-observe` gem are listed here, newest first. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and versions follow [Semantic Versioning](https://semver.org/),
with one caveat: while the version is `0.x`, the settings under `config.rails_observe` and what the gem emits may change in any
release, and every such change is listed here. Changes to what it emits also bump `CONTRACT_VERSION` (see
[CONTRACT.md](https://github.com/jeferson-sb/rails-observe/blob/poc/gems/rails-observe/CONTRACT.md)).

## Unreleased

- `exception.reported` events from requests now carry `http_status`: the status Rails answers with for that exception class (404 for
  `RecordNotFound`, 500 if unmapped), so a reader can tell a bug from a client error Rails handles by design. Additive; telemetry
  contract version 1 (unchanged).

## 0.1.1

Telemetry contract version 1 (unchanged).

- **Fixed: the app failed to boot when it replaces `ActionDispatch::RequestId`.** The request-context middleware was inserted "after
  `ActionDispatch::RequestId`", and Rails raised `No such middleware to insert after: ActionDispatch::RequestId` when it built the
  stack for any app that swaps it for a subclass of its own (Lobsters does). It is now inserted just before `Rails::Rack::Logger`,
  which follows the request id in Rails' default stack whatever the id middleware is called. Found by running the gem in a second app.

## 0.1.0 (alpha)

The first public release. Telemetry contract version 1.

- Release tag on every span (`service.version`) and event (`release`), from `KAMAL_VERSION`, `GIT_SHA`, a `REVISION` file or git.
- OpenTelemetry setup when `OTEL_EXPORTER_OTLP_ENDPOINT` is set, with a masked span per SQL statement.
- Structured JSON events through `Rails.event`, with request id and trace id, written to STDOUT or a file.
- `exception.reported` events with classified stack frames and a stable fingerprint, and the same facts on the request span.
- `app.booted` events, so a deploy shows up as a new release appearing.
- Redaction before anything leaves the app (key names, `filter_parameters`, emails, bearer tokens), configurable with
  `config.rails_observe.redaction`, plus an optional extra pass through the Logstop gem.
- The code lives in the `RailsObserve` module (never under `Rails::`), configured with `config.rails_observe`.
