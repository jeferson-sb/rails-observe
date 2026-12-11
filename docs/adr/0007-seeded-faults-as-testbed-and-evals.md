# 0007. Seeded faults as the testbed and the eval fixtures

Date: 2026-12-10
Status: Proposed

## Context

The toolkit needs problems with known causes to find, both to develop analyzers against and to
measure whether diagnoses are right (ADR 0004). Real incidents are rare, unrepeatable and
unlabelled. The example app needs failures that are realistic (the cause is a code or data
mistake, not a random sleep), switchable on and off at runtime, and strong enough to stand out
from normal variation in a development environment.

## Decision

- Faults are small, marked branches in the example app's code, behind a `Fault` module
  (`examples/ecommerce/lib/fault.rb`). They are **off by default**.
- They are switched with the `FAULTS` env var or, at runtime with no restart, `bin/faults on|off`
  (a file in `tmp/`, ignored in production). `Fault.with(...)` pins the set in tests.
- One fault per failure family, each with a known cause and a known signature:

  | Fault           | Simulates                                                    | Where it shows                                  |
  | --------------- | ------------------------------------------------------------ | ----------------------------------------------- |
  | `n_plus_one`    | Missing eager load in the orders listing                     | ~200 SELECT spans in one `GET /orders` trace    |
  | `slow_query`    | A release that ranks products by popularity with a join and aggregate | One 40 ms+ SELECT, 15x the healthy query |
  | `slow_checkout` | A third-party tax call that became slow (350 ms)             | A `tax_calculator` span on `POST /orders`        |
  | `coupon_crash`  | A dropped nil guard on unknown coupon codes                  | HTTP 500s, `NoMethodError` with stack trace      |

- Signals are sized by measurement, not by guess: each fault must move its endpoint's p50 or
  error rate clearly beyond baseline noise (the ones above do, 4x to 15x).
- `bin/traffic` produces a repeatable request mix and prints per-endpoint latency, so a fault
  can be toggled mid-run to create before/after data.
- The eval harness (Phase 2 onward) toggles a fault, generates traffic, runs the toolkit, and
  checks that the diagnosis names the seeded cause with cited evidence.

## Alternatives considered

- **A git branch per bug.** Realistic diffs and commit history (useful for blame-based
  analysis), but switching needs a redeploy and branches drift from the app.
- **Chaos tooling (latency injection proxies, kill switches).** Good for resilience, but the
  cause is outside the code, so there is nothing to localize to a file and line.
- **A load test against a naturally slow query.** SQLite on this data size is too fast for a
  naturally slow query to stand out; I measured full scans of 250k rows at 10 to 20 ms, within
  noise of a development request.

## Consequences

- The example app contains deliberate bugs behind flags. That is acceptable for a testbed and
  must stay out of any real deployment; production honours only `FAULTS`, never the file.
- The `slow_checkout` cause is a `sleep` standing in for an external call, so it exercises
  span and latency analysis but not network-level diagnosis.
- Fault signatures depend on the machine and seed size; thresholds in evals should be relative
  to a baseline run, not absolute milliseconds.
- Adding a failure family (deadlocks, memory growth, queue backlog) means a new fault, test
  and documented signature.
