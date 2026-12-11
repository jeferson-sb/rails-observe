# 0010. Tempo and Prometheus adapters

Date: 2026-12-10
Status: Proposed

## Context

ADR 0002 defines capabilities, intent-level operations and normalized value objects; ADR 0009 gives
us safe transport. This is the first implementation of the interface, on two backends of different
kinds: Tempo for traces and Prometheus for metrics and deploys. Tempo's and Prometheus' payloads had
quirks that shaped the design, found by running the adapters against the real stack.

## Decision

- **Capabilities.** `Adapters::Tempo` offers `traces` (`search_traces`, `get_trace`).
  `Adapters::Prometheus` offers `metrics` (`latency`, `error_rate`, `throughput`) and `deploys`
  (`list_deploys`). Every operation of every capability exists on every adapter and raises
  `Unsupported` where the backend lacks it, so analyzers ask `supports?` and never meet a
  `NoMethodError`.
- **Intent in, backend language out, with nothing free-form.** Callers give filters (`service`,
  `endpoint`, `release`, `min_duration_ms`, `errors_only`) and a `group_by` limited to
  `:endpoint`, `:release`, `:service`, `:status`. The adapter writes the TraceQL or PromQL. Every
  caller-supplied string goes through one quoting function that escapes quotes and backslashes and
  refuses control characters, empty values and anything over 200 characters, so a value cannot end
  its string and change the query. Nothing else reaches the query text.
- **Requests, not every span.** Metrics and trace search are restricted to server spans, so latency
  and status describe what a user experienced and not an inner SQL span.
- **One canonical id.** Tempo spells the same trace three ways: hex with leading zeros dropped in
  search results, base64 in the trace payload, and 32 hex characters in the UI. Value objects always
  carry 32 lowercase hex characters for a trace and 16 for a span, so a trace found by search is the
  same trace when fetched. A test pins this against the live Tempo.
- **Values a gap, not a zero.** Prometheus sends NaN and infinities as the strings `"NaN"`,
  `"+Inf"`, `"-Inf"`, and `histogram_quantile` returns NaN for every step with no samples. Those
  points are dropped, so a gap means "no samples". Throughput and error rate use real zeros.
  Error rate is reported as 0 for groups with no failures instead of being left out.
- **Every series carries its evidence.** A `MetricSeries` keeps the exact `query` that produced it,
  plus `raw`, so an analyzer's finding can cite it (ADR 0004). Traces and summaries keep `raw` and
  an optional `url` built from a template with `{trace_id}`.
- **Deploys are derived** (ADR 0008): the first appearance of each `service_version` in the span
  metrics. The step is the finest the window allows (15 s minimum, about 900 points), and each
  `Deploy` states its `resolution_seconds` and whether it was already running when the window began
  (`before_window`), because "first seen" is only as precise as the step.
- **The trace parser treats every list as optional** and decodes OTLP's typed values (64-bit integers
  arrive as strings). Unknown span kinds and statuses fall back instead of failing, and both the
  `batches` and `resourceSpans` shapes are accepted.
- **Fixtures are real.** Parser tests run against two traces captured from Tempo (a failed request and a
  healthy one), alongside hand-built payloads for the cases real data does not cover.

## Backend requirements this introduces

- Tempo's metrics-generator must be on with the `span-metrics` processor and `service.version` as a
  dimension (the example stack's `observability/tempo.yaml` does this). Without it, `release` filters
  and grouping on Prometheus return nothing and `list_deploys` is empty.
- The latency and error numbers are span-derived, so they exist only for traced requests, subject to
  whatever sampling the app uses.

## Alternatives considered

- **Let analyzers pass raw TraceQL or PromQL.** More power, but injection-prone, backend-specific and
  untestable across backends; this is what ADR 0002 rejected.
- **Query raw histograms and compute percentiles in Ruby.** Avoids depending on `histogram_quantile`,
  but moves a lot of data per query and ignores Prometheus' own handling of resets.
- **Use the trace's own timing for deploy detection** (the earliest trace per release). Exact, but
  needs a trace search per release and breaks on sampling; the span metrics are cheap and complete.
- **Hex or base64 as-is, converting at the edges.** Pushes the inconsistency to every analyzer.

## Consequences

- Backends are not interchangeable underneath: these adapters assume Tempo's span metrics naming
  (`traces_spanmetrics_*`). A Datadog or Sentry adapter will implement the same operations over different
  data, which is what the interface is for, but the metric names are this adapter's business.
- Percentiles from histogram buckets are estimates, accurate to the bucket boundaries.
- `get_trace` returns the whole trace; the 5 MB response limit can reject a very large one.
- The deploy list covers only releases that served requests inside the window.
