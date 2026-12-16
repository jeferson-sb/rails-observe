# Telemetry contract (version 1)

What a Rails app running `rails-observe` guarantees to emit. The toolkit (and anything else reading
this telemetry) can rely on it; changes that break it bump `RailsObserve::CONTRACT_VERSION`.

## Resource attributes (every span)

| Attribute | Value |
| --- | --- |
| `service.name` | `config.rails_observe.service_name`, else `OTEL_SERVICE_NAME`, else the app module name |
| `service.version` | The release: first of `RAILS_OBSERVE_RELEASE`, `GIT_SHA`, `KAMAL_VERSION`, `SOURCE_VERSION`, a `REVISION` file, `git rev-parse HEAD`, else `unknown` |
| `deployment.environment.name` | `Rails.env` |
| `rails_observe.contract_version` | `1` |

Spans exist only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set.

## Spans

| Span | Kind | Attributes |
| --- | --- | --- |
| Request spans (`GET /orders`) | server | from OpenTelemetry's Rack and Rails instrumentation |
| One span per SQL statement, named `SELECT products` | client | `db.system`, `db.statement` (masked: literals become `?`, comments are removed, `IN (...)` lists become `IN (?)`; at most 2,000 characters), `db.operation`, `db.sql.table` |
| One span per name in `config.rails_observe.notification_spans` | internal | the notification payload |

A request span that failed with an exception also carries:

| Attribute | Value |
| --- | --- |
| `rails_observe.exception.fingerprint` | 16 hex characters; see below |
| `code.filepath`, `code.lineno`, `code.function` | the top frame (first app frame, else first frame); the path is relative to the app root for app frames |

## Structured events

One JSON object per line (on STDOUT or in a file, see `event_destination`). Every line has:

| Field | Meaning |
| --- | --- |
| `timestamp` | UTC, ISO 8601, microseconds |
| `name` | Event name, such as `action_controller.request_completed` |
| `service`, `release`, `environment` | As in the resource attributes above |
| `trace_id`, `span_id` | Present when an OpenTelemetry span is active; join to traces |
| `payload` | The event's data (Rails applies `filter_parameters` to it) |
| `tags`, `context` | Rails.event tags and context. During a request, `context` has `request_id`, `http_method` and `path` (no query string) |
| `source` | `path:line`, only for events emitted from app code |

Events the gem itself emits:

### `app.booted`

Once per server process start (not consoles, runners or rake tasks). The toolkit derives deploys from the
first appearance of each `release`; a process cannot know a deploy happened, only that it started.

Payload: `service`, `release`, `environment`, `hostname`, `pid`, `ruby_version`, `rails_version`,
`gem_version`, `contract_version`.

### `exception.reported`

For every error passed to `Rails.error.report`, which includes unhandled request errors and job errors.

Payload:

| Field | Meaning |
| --- | --- |
| `exception_class`, `message` | The message is truncated to 500 characters, then redacted (see Redaction) |
| `fingerprint` | SHA-1 of class, top frame path and label, first 16 hex characters. Line numbers are left out so editing a file does not split one bug into two |
| `handled`, `severity`, `source` | From `Rails.error.report` (`source` is `application.action_dispatch` for request errors) |
| `http_status` | Request errors only (`source` is `application.action_dispatch`): the HTTP status Rails answers with when this exception class escapes a request, from `rescue_responses` (404 for `ActiveRecord::RecordNotFound`, 422 for a failed CSRF check, 500 if unmapped). Absent for job errors. Optional for readers: added after gem 0.1.1, without a contract version bump |
| `top_frame` | The first app frame, else the first frame |
| `frames` | Up to `max_frames` (25) frames, in backtrace order |
| `cause` | `exception_class` and `message` of `error.cause`, if any |

Each frame is `{ kind, path, line, label, package }`:

| `kind` | `path` | `package` |
| --- | --- | --- |
| `app` | relative to the app root | `null` |
| `gem` | relative to the gem directory | gem name and version, for example `activesupport-8.1.4.1` |
| `ruby` | absolute | `null` |

## Rails' own events

The built-in `Rails.event` events (`action_controller.request_started`, `action_controller.request_completed`,
`active_job.*`, ...) pass through the same subscriber, so they carry the same fields.

## Redaction

Everything the app emits is redacted by one `Redactor` (ADR 0017), on by default:

- **JSON events:** `payload`, `tags` and `context` are redacted before they are written.
- **Spans:** attributes and events (including recorded exceptions) are redacted just before export, when traces go
  out over OTLP. With another `OTEL_TRACES_EXPORTER` the gem warns at boot and spans are **not** redacted.
- **What is hidden:** the value of any key containing `passw`, `secret`, `token`, `_key`, `authorization` or
  `credential`, plus the app's `filter_parameters` (strings, symbols and regexps; procs are skipped); emails
  (`[email]`), bearer tokens and credentials in URLs in any text; and whatever `config.rails_observe.redaction`
  adds (`keys`, `patterns`, `emails`, `drop_attributes`, `use_filter_parameters`).
- Optionally, with `redaction.logstop` on and the app's own `logstop` gem installed, what Logstop finds (phones, SSNs, cards, URL-encoded emails; IP and MAC on request) is hidden too, as `[redacted]`. Off by default.
- Masked values read `[redacted]`. Redacting twice changes nothing; a pattern that times out hides the whole text.
- SQL statements are masked separately and always, as above.

This is pattern matching, not a guarantee: a secret with no telling key name or shape passes through.

## Not guaranteed yet

- **Metrics from the app.** Metrics come from spans (Tempo's span metrics); the app emits none.
