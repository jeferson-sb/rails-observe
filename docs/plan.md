# Plan

Proof of concept, all Ruby, developed in Docker. Decisions: [ADRs](adr). Each phase ends with
something runnable and an exit check; later phases are only as firm as the earlier ones prove out.

## Phase 0: Testbed (done, see [ADR 0007](adr/0007-seeded-faults-as-testbed-and-evals.md))

Give the example app something realistic to break, and a way to break it on purpose.

- [x] Minimal domain in `examples/ecommerce`: products, orders, coupons, order items; `GET /products`,
  `GET /orders`, `POST /orders`.
- [x] Four seeded faults toggled at runtime (`bin/faults`): `n_plus_one`, `slow_query`, `slow_checkout`,
  `coupon_crash`. Each is covered by tests, on and off.
- [x] `bin/traffic` generates a request mix and prints per-endpoint latency.
- [x] SQL statements as spans (`lib/telemetry/sql_spans.rb`); OpenTelemetry Ruby has no SQLite instrumentation.
- [x] Dev environment for `gems/*`: done in Phase 1, where the first gem appears.

**Exit (met):** each fault is visible by hand in Tempo (TraceQL), Prometheus (span metrics) and the JSON
events; the crash carries its `NoMethodError` and stack trace on the span.

**Requested by the user, to do when the gem starts handling model data (ActiveRecord attributes in events or
spans, `RecordInvalid` and similar messages that embed values, SQL literals):** an option to redact sensitive
information, off the shelf for the common cases (it should honour `config.filter_parameters`) and configurable
per app. It belongs in one place that every outgoing path goes through (events, exception messages, span
attributes), not scattered per call site.

**Status (2026-12-10): done ([ADR 0017](adr/0017-redaction.md)).** The SQL-literal part could not wait. Reading real traces showed Rails puts values in the
SQL text, which leaked into every trace, so SQL statements are now always masked at the source and fingerprinted
on read ([ADR 0012](adr/0012-sql-statements-are-masked-at-the-source-and-fingerprinted-on-read.md)). The configurable
option then followed: one redactor for event payloads and span attributes/events (exception messages included) in the
app, honouring `filter_parameters`, and one policy over every CLI and MCP output in the toolkit.

**Carried into later phases**

- Phase 1 should take over `SqlSpans` so any adapter gets SQL spans, and add the exception class and message
  to Rails' `action_controller.request_completed` event (today a 500 shows only `status: 500`; the detail
  lives on the span).
- Fault signatures vary by machine, so evals compare against a baseline run, not fixed milliseconds.

## Phase 1: In-app gem (`rails-observe`) (done, see [ADR 0008](adr/0008-in-app-gem-owns-the-telemetry-contract.md))

- [x] `gems/rails-observe` with a Railtie: `service.version` from the environment (`KAMAL_VERSION`, `GIT_SHA`, ...),
  `deployment.environment.name`, OpenTelemetry setup, SQL spans (moved from the example app), structured JSON
  events and request context (moved from the example app).
- [x] Exceptions through `Rails.error`: `exception.reported` event and span attributes with classified frames
  (app/gem/ruby), top app frame and a line-independent fingerprint.
- [x] `app.booted` event from server processes, replacing the planned `deploy.*` events: a process only knows
  it booted with release X, so the toolkit derives deploys from the first appearance of each release.
- [x] `CONTRACT.md` specifies everything emitted, versioned by `CONTRACT_VERSION`.
- [x] Dev environment for the gems (`docker compose run --rm gems`); the example app builds with the monorepo
  root as Docker context.
- [x] Tempo span metrics carry a `service_version` label, so Prometheus can compare releases.
- [x] Production image builds from the monorepo root (`docker build -f examples/ecommerce/Dockerfile .`) and
  boots in production mode with the gem loaded, the release from `KAMAL_VERSION`, events on STDOUT and the text
  logs replaced. Not verified: an actual `kamal deploy` to a server.

**Exit (met):** all 3,194 events emitted after the change carry the release, and every request span carries
`service.version`. Simulating a deploy (`v1` then `v2` with `slow_checkout`) shows `POST /orders` p95 of
58 ms on `v1` against 492 ms on `v2` in Prometheus, and p50 25 ms against 392 ms in Tempo. The seeded crash
produces an `exception.reported` event pointing at `app/services/place_order.rb:43`. The gem has 43 tests,
the example app 28.

**Found while building it:** the request-context `path` used `filtered_path`, which includes the query string
and would copy unfiltered secrets into every event of a request; it is now the path only.

## Phase 2: Toolkit core, Tempo and Prometheus adapters, first analyzers

- [x] Transport layer (done, see [ADR 0009](adr/0009-read-only-transport-layer.md)): `gems/rails-observe-toolkit`
  with `ReadOnlyClient` (GET only, endpoint allowlist, timeouts, response cap, budget, audit log) and raw Tempo
  and Prometheus clients. 75 unit tests against a real local HTTP server, 11 integration tests against the
  example stack. The live run found two things the unit tests could not: Tempo trims leading zeros from trace
  ids (about 1 in 10 are shorter than 32 characters), and its `/ready` can stay 503 for many minutes after a
  restart.
- [x] Capability interface, value objects and the Tempo (`traces`) and Prometheus (`metrics`, `deploys`)
  adapters (done, see [ADR 0010](adr/0010-tempo-and-prometheus-adapters.md)). 134 unit tests and 21 live tests;
  the live run against real release history shows `POST /orders` latency and error rate by release, matching
  what the example app was set up to do. It found two bugs the unit tests missed: Prometheus sends NaN as a
  string that `Float()` rejects, and a 60 s deploy step could not tell apart releases booted 47 s apart.
- [x] Analyzers (done, see [ADR 0011](adr/0011-analyzers-report-findings-with-evidence-and-limits.md)): slowest
  endpoints, span self-time breakdown, repeated queries (added: it is how an N+1 shows up) and before/after-deploy
  comparison. Each returns findings with repeatable evidence and says in `limits` what it could not check.
  200 unit tests and 29 live tests; against real data the deploy comparison finds all four seeded faults between
  two releases, `self_time` puts the checkout slowdown in `tax_calculator` (87% of the request) and the products
  slowdown in the one SQL query (80%), and `repeated_queries` finds the N+1 (50 and 57 runs per request).
- [x] CLI (done, see [ADR 0014](adr/0014-cli.md)): `slow`, `deploy-diff`, `self-time`, `repeated-queries`, `deploys`
  and `doctor`, with text, `--json` and `--evidence` output, a settings file whose secrets come only from the
  environment, and `bin/rails-observe` to run it against the example stack. Standard library only (`OptionParser`,
  not Thor: a deliberate change to ADR 0006 to keep the toolkit dependency-free). `doctor` checks the data, not just
  the connection (span metrics, release label, contract version, SQL masking). 67 new tests, including `doctor`
  against HTTP servers serving the real trace fixtures; run live, it reports all ten checks correctly and each
  analyzer command reproduces the eval's findings from the terminal.
- [x] Seeded-fault eval harness (done, see [ADR 0013](adr/0013-seeded-fault-evals.md)): `bin/eval` boots the
  example app as six releases (a healthy baseline, a healthy control and one per fault), gives each traffic, and
  scores the analyzers: each fault must produce exactly its expected finding and nothing else, with a separate
  "inconclusive" verdict when the data cannot decide. It replaced the hand-run live analyzer tests, which depended
  on history that ages out. **Result: the first run scored 7/9 and found two things, the second run on fresh
  releases and traffic scored 9/9.** The first failures were an analyzer false positive (percentile estimates
  swinging across a histogram bucket edge, fixed by requiring a 2x change) and a real side effect the expectation
  had missed (crashing requests are slower in development, now an explicit `allowed` side effect).
  Not yet known: how often a run fails by chance. Two runs is a start, not a noise floor; repeat it before
  trusting the thresholds.

**Exit (met):** the CLI correctly identifies the slow query, the N+1 and the regression with cited evidence. Phase 2
is done. At that point it could not yet explain an exception (Phase 3), remember past incidents (Phase 5), or involve a
model at all.

## Phase 3: MCP server and stack-trace explainer (done)

Decisions made in the Inbox: the `mcp` gem, pinned and wrapped; a local checkout for source.

- [x] Safe source reader (ADR 0016): code, `git blame` and history from a local checkout, read at the commit the release
  names when the checkout has it (a later local edit changes nothing, shown live), the working tree otherwise, with a
  warning. File names from telemetry are untrusted: only source-like relative paths inside the checkout, no symlink
  escapes, a fixed list of read-only git commands, no shell. A mutation check confirmed the symlink tests fail without
  their guard. A test caught a real bug: `git show rev:path` is relative to the repository root, so in a monorepo it read
  the wrong file; it now uses `rev:./path`.
- [x] `explain` (analyzer, CLI command and tool): groups exceptions on failed requests, parses Ruby stack text, finds the
  first app frame, reuses the in-app gem's fingerprint, shows the failing code, blame and recent changes, and scrubs
  messages of emails, tokens and credentials. Exceptions come from the traces' `exception` span events, not from the in-app
  gem's log events as first planned, because there was no logs backend yet; Phase 4 added one, and `explain --from logs` reads those events.
- [x] MCP server (ADR 0015): `rails-observe mcp` serves six read-only tools. No tool takes a query, path or command;
  undeclared arguments are errors; every backend request is a `GET`; each call has a fresh budget; every result is marked
  untrusted and capped at 60 KB. Tested in-process, and end to end against the real subprocess over stdin/stdout.
- [x] Evals: the `coupon_crash` scenario must now be explained as `NoMethodError` in `PlaceOrder#discount_percent`
  at `app/services/place_order.rb` with the failing line `coupon.percent_off` shown, and a healthy release must produce no
  exceptions. **A third full run scored 11/11** on fresh releases and traffic.
- [x] 119 new tests (toolkit: 313 to 432); an MCP session driven through `bin/rails-observe mcp` against the live stack.

**Exit (met):** an MCP client explains the seeded exception with cited findings, code and blame. Not verified: a particular
agent product (Claude Code) connecting to the server; the protocol is tested with a hand-written client and through the
gem's own request handling, not with a real agent.

## Phase 4: Logs and a second backend family (done; Sentry not verified against the real service)

Decisions made in the Inbox: Loki for logs; Sentry built against its documented API and a fake server only, no real account for now.

- [x] **4a, logs ([ADR 0019](adr/0019-logs-backend-and-exception-sources.md)):** Loki and Grafana Alloy in the example stack (Alloy tails the app's
  `log/events.jsonl`); a read-only Loki client, `search_logs`, a `LogEvent` type; `doctor` checks it; the exception analyzer now takes
  occurrences from traces **or** logs (`explain --from logs`, the `source` argument of the tool), and a test shows the same exception gives
  the same finding from either. The eval suite requires the seeded crash to be explained from the logs. Checked live. The interface needed
  one change: an occurrence was tied to a trace and became a reference.
- [x] **Evals with the logs checks:** 13/13 on a run with the machine idle. A first run, with test suites running in the same Docker VM, scored 9/13: the two new log
  checks passed but four deploy comparisons failed because every release after the baseline looked 3-5x slower on every endpoint, even the healthy control. The
  idle rerun passed, which fits load as the cause, but it is two runs, not a proof; `bin/eval` now says to leave the machine idle.
- [x] **4b, Sentry (`errors` capability, [ADR 0020](adr/0020-sentry-as-the-errors-backend.md)):** a read-only client (three organization-scoped GETs; the
  project endpoint is deprecated), the adapter, and `explain --from sentry` / `source: "sentry"` (issues with Sentry's own counts). One test
  shows the same exception gives the same finding from traces, logs and Sentry. **Built from Sentry's documentation and a fake server; never run
  against a real Sentry.** The unchecked assumptions (window semantics of the issue list, how the Ruby SDK names functions, so fingerprints may
  not match the gem's) are listed in the ADR. One live check closes it once there is a project and an `event:read` token.

**Exit:** the same analyzers run unchanged against both families; interface adjusted where it was not.

## Phase 5: Investigation loop and memory (done; run for real on one model)

Decisions made in the Inbox: provider-neutral (the `ruby_llm` gem, Gemini first, not the `anthropic` gem), SQLite for memory,
findings sent to a model only for the example app for now ([ADR 0018](adr/0018-investigation-loop-and-llm-providers.md)).

- [x] `investigate`: explore with the read-only catalog tools, then conclude with no tools from the numbered evidence; `Diagnosis`
  format; citation checks in code (invented ids removed, uncited hypotheses shown as guesses, `high` needs two); the model's words
  redacted; budgets; refuses services not in `llm.allowed_services`.
- [x] Incident memory in SQLite (`sqlite3` gem): recall by exception fingerprint and endpoint, `feedback`, `incidents`; everything
  stored is redacted first.
- [x] Tested without a key (565 toolkit tests at the time): including the real `ruby_llm` path against a fake Gemini on localhost, and a live
  run through the real CLI, Tempo and Prometheus with a scripted provider (investigate, confirm, investigate again: recalled).
- [x] First real run (Gemini, `gemini-flash-latest`, the seeded `coupon_crash`): correct cause, three real citations, none invented,
  24,861 tokens. It repeated tool calls and spent most of the call budget, so the loop is wasteful. One easy case proves little:
  the other faults and the control are what `bin/eval-investigate` measures.
- [x] Eval suite for diagnosis quality (`bin/eval-investigate`, scored on a recorded `bin/eval` run): the leading hypothesis must be at
  least medium confidence and cite the finding that shows the seeded fault; the healthy control must not be blamed; a confirmed
  incident must be recalled on a repeat. The question names the two releases, never the fault. Judged by the evidence cited, not
  the model's wording. Tested with canned diagnoses (26 tests) and smoke-tested live with a fake key (every check inconclusive,
  none passed). **First real measurement (2026-12-11, `gemini-3.5-flash-lite`, free tier, one sample per scenario): all six checks
  passed**: the leading hypothesis cited the finding that shows each seeded fault (the repeated order query, the slow products
  query, the slow tax calculation, the `NoMethodError`), the healthy control was not blamed, and the confirmed coupon incident was
  recalled on a repeat. One scenario (`slow_checkout`) hit the provider's 503 "high demand" after the two waits and passed on a rerun of
  that scenario alone. Earlier attempts were inconclusive, never a pass: `gemini-3.8-flash` ran out of free quota (a full run is about
  40 requests) and `gemini-2.5-flash-lite` is closed to new users. Read it as encouraging, not as a rate: one sample each, a small model,
  and the faults are the obvious seeded ones. Token cost per investigation was not recorded. The runner waits out busy and rate-limit
  errors twice (30 s, 60 s) and `EVAL_SCENARIOS` runs only some scenarios. The analyzer evals scored 11/11 again (four in a row). 
- [x] Deploy-comparison noise in `bin/eval`: one run scored 9/11 (and an earlier one 7/9) because the baseline, which every release is
  judged against, was measured on a slow window (`GET /products` p95 63 ms against 26-32 ms in the other four runs), so every
  comparison reported a false change. The warm-up is now 30 s (was 10) and the baseline gets twice the timed traffic. Three
  consecutive runs after the change scored 11/11 with baselines of 32, 31 and 30 ms. That is evidence, not proof: if one run in five
  had a bad baseline, three clean runs would still happen about half the time. The check itself was not loosened.

**Exit:** root cause for each seeded fault in one command, with confidence and queries listed;
the repeated fault is recognised from memory.

## Stretch

Datadog adapter; team-shared memory; recommendations wired to a human approval flow.

## Open items

- Check the MCP server with a real agent (Claude Code); so far only a hand-written client.
- Check the Sentry adapter against a real project (needs a token with `event:read`, and `sentry-ruby` in the example app); see ADR 0020.
- Repeat the diagnosis evals to see how stable they are, and record tokens per investigation, so the cost is a number.
- Ship the app's stdout events to Loki in production (Alloy reading container logs); only the development file route exists.
- Which model `investigate` should default to; `gemini-3.5-flash-lite` is what the evals used, not a considered default.
- How the toolkit finds the app's checkout when running in CI (with the gem installed, `source_root` in the settings file is how).
- Both gems are published as 0.1.0 alphas ([ADR 0021](adr/0021-publishing-the-toolkit-to-rubygems.md), [ADR 0023](adr/0023-publishing-the-in-app-gem.md)). The second-app trial ([trials/lobsters](../trials/lobsters/README.md)) found three things:
  - **Release `rails-observe` 0.1.1**: the fix for apps that swap `ActionDispatch::RequestId` is committed, but 0.1.0 on rubygems.org still fails to boot such apps.
  - `deploy-diff` should account for request volume, so a handful of requests per step does not produce findings.
  - Record the HTTP status an exception maps to (404 for `RecordNotFound`) and rank 5xx above 4xx in `explain`.
  - Still to do: run CI against Rails 8.2.
