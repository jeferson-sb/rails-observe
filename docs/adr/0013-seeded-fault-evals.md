# 0013. Seeded-fault evals

Date: 2026-12-10
Status: Proposed

## Context

ADR 0007 built a testbed of injectable faults and ADR 0004 promised an eval suite that checks whether the
toolkit finds the real cause. Until now that check was manual: a person ran two releases by hand, then ran
tests that depended on those release names existing. That does not scale to new analyzers, does not catch
false positives, and cannot run unattended.

## Decision

- **A run produces its own history.** `bin/eval` boots the example app as a series of releases with unique names
  (`eval-<run id>-<scenario>`), gives each 75 seconds of `bin/traffic` after a warm-up, and writes a manifest of
  what ran and when. Nothing depends on earlier runs.
- **Scenarios**: a healthy `baseline`; a healthy `control`, a second healthy release judged against the baseline,
  which measures false positives; and one release per fault (`n_plus_one`, `slow_query`, `slow_checkout`,
  `coupon_crash`).
- **Faults are judged against the baseline and must produce exactly the expected finding.** The deploy comparison
  for `slow_query` must report a latency regression on `GET /products` and nothing else. A second, unrelated
  finding fails the check, so noise costs points as surely as a miss.
- **An expectation can allow real side effects.** `expected` findings are required; `allowed` ones are tolerated if
  reported and not required; anything else fails. The one use so far: `coupon_crash` allows a latency regression on
  `POST /orders`, because in development a crash renders Rails' debug error page and failing requests really are
  slower (measured median 97 ms against 25 ms for successful ones in the same release). An allowance needs a
  measurement behind it, written next to it in the catalog.
- **Trace-level checks too.** `n_plus_one` must show the `order_items` and `products` lookups repeated at least 20
  times per request; `slow_query` and `slow_checkout` must show most of the request in the expected span; the
  control must show no repeated query.
- **Three verdicts, not two.** `pass`, `fail`, and `inconclusive` for when the data cannot decide (too few samples,
  no traces, a backend that is down). Inconclusive is never a pass, and has its own exit code, so an eval that
  could not run does not count as evidence the analyzers work.
- **Checks every analyzer must satisfy**, applied to every report: each finding carries evidence, and no SQL
  literal or email appears anywhere in it (ADR 0012).
- **Preconditions are verified, not assumed.** Before measuring a release, `bin/eval` asks the app which faults are
  on and aborts if they differ from the scenario, so a stray fault file cannot turn the "healthy" baseline
  faulty and quietly poison every comparison.
- **Split by what each side can do.** The shell script drives Docker on the host, which the toolkit's container
  cannot; the Ruby harness in the toolkit reads the manifest and scores. The catalog of expectations is Ruby code
  with its own unit tests (a scorer that is wrong is worse than none).
- **Exit codes** are 0 (all pass), 1 (a check failed), 2 (a check could not be decided), 3 (setup failed).
  Results are also written as JSON.

## What the first full run showed

The first run scored 7 of 9. Both failures were unexpected extra findings, and each needed a decision about
whether the analyzer or the expectation was wrong, made from measurements and not by loosening the check:

- A "latency improvement" on `GET /orders` that no fault touched was **an analyzer false positive**: bucket
  quantization (see ADR 0011). The analyzer was changed.
- A latency regression on `POST /orders` in `coupon_crash` was **real**: failing requests are slower in
  development. The expectation was changed, narrowly, to allow exactly that.

Changing the analyzer after seeing that data risks fitting it to the data, so the fix rests on a reason that does
not depend on it (the bucket factor), and a second run with fresh releases and traffic was used to confirm it.

## Alternatives considered

- **Reuse existing history and skip the run.** Fast, but the history changes, depends on a person having run it, and
  cannot prove a new analyzer works.
- **Fix the clock and replay recorded telemetry.** Deterministic and quick, and a good addition later for
  regression tests, but it exercises none of the real pipeline (exporters, Tempo's metrics generator, Prometheus
  ingestion), which is where several real bugs have been.
- **Boot the app from the Ruby harness.** Needs the Docker CLI inside the toolkit container, or a socket mount, for
  little gain.

## Consequences

- A full run takes about 13 minutes and recreates the example app's container six times; the app is restored to
  its defaults at the end.
- Traffic is random, so a run can be unlucky. A failure that does not reproduce is information about the noise
  floor of the thresholds, not something to ignore.
- The catalog is the specification of what "finds the fault" means. Adding an analyzer or a fault means adding
  expectations, and a fault with no expectations scores inconclusive rather than being skipped.
- Only faults that leave a trace in metrics and traces can be tested this way. A fault that changes behavior
  without changing telemetry is invisible to the toolkit by construction.
