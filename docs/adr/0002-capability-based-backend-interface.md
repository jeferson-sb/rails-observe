# 0002. Backend interface: capabilities and intent-level operations

Date: 2026-12-10
Status: Proposed

## Context

The toolkit must work with Grafana's stack (Tempo, Prometheus, a log store), Sentry,
Datadog and others behind one interface. Their query languages (PromQL, TraceQL, Datadog
query syntax, Sentry search) don't translate into each other, and their data models differ:
Sentry has issues with stack traces, Tempo has traces and spans, Datadog has all of it.

## Decision

- Adapters implement **intent-level operations** grouped by **capability**, not a query
  language. An adapter declares the capabilities it supports; the rest raise
  `Unsupported`.

  | Capability | Operations                                                          |
  | ---------- | ------------------------------------------------------------------- |
  | `errors`   | `list_issues`, `get_issue`, `get_event` (with stack trace)           |
  | `traces`   | `search_traces`, `get_trace`                                         |
  | `metrics`  | `latency` (by endpoint/route), `error_rate`, `throughput`            |
  | `logs`     | `search_logs`                                                        |
  | `deploys`  | `list_deploys`                                                       |

- Results are small normalized value objects (`Issue`, `Trace`, `Span`, `MetricSeries`,
  `LogEvent`, `Deploy`) whose field names follow **OpenTelemetry semantic conventions**.
  Each keeps a `raw` field and a `url` back to the backend UI.
- Every operation requires a time window and a limit. There is no unbounded query.
- No raw-query passthrough for agents. A human-only escape hatch may exist in the CLI.
- Build the first two adapters from different families (Tempo plus Prometheus, then Sentry)
  before treating the interface as stable.

## Alternatives considered

- **A universal query language.** Lowest-common-denominator or a translation layer nobody
  can fully trust, and it leaks backend details when translation fails.
- **Expose each backend's native query tool to the agent.** Maximum power, but the agent
  must know PromQL, TraceQL and Datadog syntax, queries are unbounded, and nothing is
  portable or testable across backends.
- **Use vendor MCP servers as the backends.** Less code. Deferred: each server's tool
  surface (including any write tools) and stability must be checked, and analyzers would
  depend on tools we don't control. The adapter interface leaves this option open.

## Consequences

- Adding a backend means implementing some operations, not learning our DSL.
- Analyzers (ADR 0004) are written once against the interface and work on any backend
  that has the capabilities they need.
- Backend-specific strengths (Datadog's anomaly detection, Sentry's grouping) are only
  reachable through the normalized fields and `raw`, until we add operations for them.
