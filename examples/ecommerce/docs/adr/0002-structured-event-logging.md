# 0002. Structured logs with Rails.event

Date: 2026-12-10
Status: Accepted. The decision stands; the implementation (`StructuredEvents::JsonSubscriber`,
`StructuredEvents::RequestContext`) moved into the `rails-observe` gem as
`Rails::Observe::Events::*`, now configured with `config.rails_observe.*`. The telemetry
contract is in `gems/rails-observe/CONTRACT.md` at the monorepo root.

## Context

Rails text logs ("Started GET", "Processing by", "Completed 200") are hard to query,
carry no consistent fields, and can't be tied to the traces from
[ADR 0001](0001-observability-stack.md). Rails 8.1 adds `Rails.event`
(`ActiveSupport::EventReporter`): framework and app code emit named events with a
payload, tags and a per-request context, and subscribers decide where they go.

## Decision

- **Subscriber:** `StructuredEvents::JsonSubscriber` writes each event as one JSON line:
  `timestamp`, `name`, `service`, `payload`, `tags`, `context`, plus `trace_id`/`span_id`
  from the active OpenTelemetry span, and `source` for events emitted from app code.
- **Destination:** production writes to STDOUT, which `kamal app logs` and Docker log
  drivers already collect. Development writes to `log/events.jsonl` so the console keeps
  its readable text logs. Test registers no subscriber.
- **Request context:** `StructuredEvents::RequestContext` middleware (after
  `ActionDispatch::RequestId`) sets `request_id`, `http_method` and `path` on every event
  in the request, including Rails' own `action_controller.request_started`.
- **No duplicates in production:** the text subscribers for `action_controller` and
  `active_job` are detached, because `action_controller.request_*` and `active_job.*`
  events carry the same information.
- **Domain events:** app code emits `Rails.event.notify("order.placed", order_id: order.id)`.
  Names are `noun.past_tense_verb`, payload keys are symbols, and payloads hold ids and
  amounts, never whole records. Rails applies `config.filter_parameters` to payloads.

## Alternatives considered

- **Lograge or Semantic Logger.** Mature and widely used, but they reformat the text log
  pipeline, while `Rails.event` is the framework's own mechanism and also covers jobs,
  mail and storage with one schema.
- **Writing JSON through `Rails.logger`.** The tagged logger would wrap each JSON line in
  `[request_id]` prefixes and level formatting, so lines would no longer parse as JSON.
- **Ship events to the OpenTelemetry Logs SDK.** Not worth it yet: Ruby's logs SDK is early,
  and `trace_id` in the JSON already lets Grafana link logs to traces.

## Consequences

- Production STDOUT now mixes JSON events with remaining plain-text lines (Rails' Rack
  logger still prints `Started GET ...`, and anything calling `Rails.logger` directly).
  Log shippers should parse JSON lines and keep the rest as raw text.
- Debug-level events (SQL, view rendering) are only emitted in development, where Rails
  enables debug mode.
- Event names and payload keys become a contract for dashboards and alerts; renaming one
  is a breaking change.
- Logs are not yet searchable in Grafana: that needs a log store (Loki) and a shipper,
  which is a separate decision.
