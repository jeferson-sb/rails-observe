# 0011. Analyzers report findings with evidence and limits

Date: 2026-12-10
Status: Proposed

## Context

ADR 0004 says investigations are evidence-first: deterministic analyzers produce findings and a model may
only reason over them. This is the first implementation: four analyzers over the Tempo and Prometheus
adapters. The question was what an analyzer returns, how it handles thin or missing data, and how it avoids
overstating what it knows.

## Decision

- **An analyzer returns a `Report`**: `findings` and `limits`. A finding has a stable `kind` symbol for
  programs, a `claim` sentence that states only what the data shows, the `data` behind it by name, and
  `evidence`. Everything serializes to JSON for the CLI and MCP server.
- **Evidence is repeatable.** Each item names the backend, the operation, its filters and window, and the
  exact query the adapter sent (TraceQL or PromQL), plus a UI link when one is configured. Anyone can rerun it.
- **Silence is never "all fine".** When there is no data, too few samples, thin traces, an unseen release or a
  missing capability, the report says so in `limits`. Thresholds are explicit and overridable
  (`min_ratio`, `min_delta_ms`, `min_error_delta`, `min_points`).
- **The four analyzers**:
  - `SlowestEndpoints`: ranks endpoints by the *median* of per-step p95 over the window, with the worst step
    beside it, so one bad minute does not decide the ranking.
  - `DeployComparison`: compares each endpoint's latency and error rate between two releases (the two newest
    by default), measuring each release only over the time it served. Reports failures first, then slowdowns,
    then improvements, biggest first. Uses the finest step the window allows (15 s minimum), because a release
    often serves only a few minutes.
  - `SelfTime`: a span's duration minus the time its children cover (overlaps counted once, children clipped
    to the parent), added up by span name across sampled traces.
  - `RepeatedQueries`: counts each query shape per request and reports shapes that run many times, the
    signature of a query in a loop.
- **Trace analyzers sample.** They search for matching traces and fetch a handful whole (5 by default), at
  the cost of one search plus one fetch each against the call budget, and say when fewer matched.
- **Queries are compared by shape, never by text.** SQL statements are fingerprinted (literals to `?`,
  comments dropped, `IN` lists collapsed) before grouping, and findings carry only the fingerprint. See ADR 0012.
- **Claims are statements of fact, not diagnoses.** "50 times per request" is a finding; "this is an N+1" is a
  `hint` in the data for the model to weigh. Causes are the model's job (ADR 0004), with these as its evidence.
- **Analyzers depend on adapters through the capability interface**, and refuse to be built over an adapter
  that lacks the capability they need.

## What running them on real data changed

- `RepeatedQueries` first grouped by statement text, found nothing on a trace with 115 queries, and led to
  the discovery that statements contain their values (ADR 0012).
- `DeployComparison` with a 60 s step refused every comparison for lack of samples; the adaptive step fixed
  it. It now finds all four seeded faults between two releases, in the right order.
- A named release that was never seen produced the note "Could not compare nil with nil": caught by a test.
- **The eval (ADR 0013) caught a false positive the hand-run data never showed.** A p95 sitting on a bucket edge
  was estimated as 53 ms in one release and 32 ms in another, with 91% and 95% of requests under 32 ms, and the
  comparison reported a "latency improvement". Tempo's latency buckets double in width, so an estimate is only
  reliable to about a factor of 2. The default `min_ratio` went from 1.5 to 2.0, the seeded faults (4 to 15 times)
  are unaffected, and the report states that smaller latency changes are not reported.

## Alternatives considered

- **Return a verdict ("regression: yes").** Hides the numbers and thresholds that make it checkable.
- **Compare fixed time windows (before and after a timestamp).** Simpler, but traffic and overlap during rolling
  deploys blur it; per-release measurement does not.
- **Let the model read raw series and traces.** What ADR 0004 rejects: unbounded, untestable, uncitable.

## Consequences

- Medians of per-step values are robust, but the steps overlap (each p95 uses a rate window longer than the
  step), so the effective number of independent samples is smaller than the point count.
- Percentiles come from histogram buckets and are accurate to the bucket boundaries; reported in `limits`.
- Sampling five traces is cheap but can miss a rare path; the report states how many traces it used.
- Thresholds are defaults, not truths; the right values depend on the app.
