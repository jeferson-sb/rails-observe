# 0019. A logs backend (Loki), and exceptions from more than one source

Date: 2026-12-11
Status: Proposed

## Context

ADR 0002 declares a `logs` capability, but nothing implemented it, and the exception analyzer (ADR 0016) only knew how to read span
events from traces. Phase 4's exit is that the same analyzers run unchanged against more than one family of backend, with the
interface adjusted where it was not general enough. Logs are the first test: the in-app gem already emits an `exception.reported`
event for every reported error, with the class, message, fingerprint and structured frames, whether or not a request failed.

## Decision

- **Loki is the logs backend**, run in the example stack with **Grafana Alloy** as the shipper (Promtail has reached end of life).
  In development the app writes its JSON events to `log/events.jsonl`, which Alloy tails read-only, so no Docker socket is needed.
  It ships only new events (`tail_from_end`): the file held half a million lines, and Loki refuses samples older than a week.
  Loki's usage reporting to Grafana is off. In production the events go to stdout, and shipping container logs is not set up here.
- **Few labels, the rest stays in the line.** `service`, `release`, `environment` and the event name are labels; `trace_id` is not,
  since a label per trace would create a stream per trace. A trace id is found with a `| json` filter instead.
- **The adapter offers one intent, `search_logs`** (service, release, event name, trace id, text, limit, always within a window),
  never raw LogQL. Every value goes through the same quoting as TraceQL and PromQL, and a test asserts the query's structure for a
  hostile value (and fails if the escaping is removed). The Loki client's allowlist has only GETs of `query_range`, `labels`,
  `label/<name>/values` and `ready`: no push, tail or delete.
- **`LogEvent` is the normalized result**, with a derived `severity` (`error` for a reported exception or a 5xx response), because
  the gem's events carry none. A line that is not one of the gem's events keeps its text and has no event name.
- **The exception analyzer takes occurrences from a source.** `ExplainExceptions` still groups by fingerprint, finds the first app
  frame and attaches code, blame and history, but an `Occurrence` now carries a `ref` and an optional `trace_id` instead of a whole
  trace, and the analyzer has two entry points: `for_endpoint`/`for_trace` (span events) and `for_logs` (`exception.reported`
  events). The gem's events carry structured frames, so nothing is parsed. The same exception gives the same exception class,
  fingerprint, top frame, call path and counts from either source, and a test asserts it.
- **Exposed as a source choice.** `explain --from logs` and the `source` argument of the `explain_exceptions` tool (so the
  investigation loop gets it too). Arguments that make no sense for logs (`trace_id`, `endpoint`) are refused, not ignored.
- **Measured by the evals.** `bin/eval` also requires the seeded crash to be explained from the logs, with the failing line, and the
  healthy control to report none. Without a logs backend these checks are inconclusive, never a pass.

## Alternatives considered

- **Promtail**, the older shipper: end of life.
- **Alloy reading Docker's container logs** (the production route): needs the Docker socket mounted into a container, a wider grant than
  reading one file.
- **A separate "log errors" analyzer**: simpler, but it would duplicate the grouping and the code context and show nothing about
  whether the analyzer is backend-independent, which is the point of the phase.
- **Letting an agent write LogQL**: the same objection as ADR 0002 for any query language.

## Consequences

- The interface needed one change: the analyzer's occurrence was tied to a trace and had to become a reference. Everything else in
  ADR 0002 held for a second family.
- Log lines are text anyone could have influenced, so they pass through the same redaction as every report (ADR 0017), and are
  untrusted like any tool result.
- Severity is derived from two rules, and only for the gem's own events. Other log sources need their own rules.
- The Alloy and Loki images and the shipper's config are test scaffolding for the example; Loki has no retention configured.
- A log search reads at most 200 events, newest first; the report says when a full page was read, so older exceptions are not counted.
