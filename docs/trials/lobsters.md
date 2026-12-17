# Trial: rails-observe on Lobsters

Does the toolkit work on a real app we did not write? On 2026-12-16 we ran both gems against [Lobsters](https://github.com/lobsters/lobsters), the
open-source link aggregator behind lobste.rs (commit `4c72868`: Rails 8.1.4.1, Ruby 4.0.10, SQLite, Solid Queue).

**Setup.** Lobsters in development mode in Docker, with its own fake data (54 users, 110 stories, 1,197 comments), sending traces to the same
Tempo, Prometheus and Loki stack as the example app. Its code was not edited (the project forbids LLM contributions, and nothing was sent
back to them); the gem was added through a wrapper Gemfile outside their checkout. Traffic was a reading-heavy mix of its main pages,
about 1,500 requests per release over 90 seconds, plus a few malformed requests. Each run was a new release label (`v1`, `v2`, ...) on
identical code, so any difference between releases is noise, which makes it a control.

## Runs and results

| Run | What was running | Result |
| --- | --- | --- |
| 1 | `rails-observe` 0.1.0 from rubygems.org | **The app did not boot.** Lobsters replaces Rails' request-id middleware with a subclass of its own, and the gem inserted itself "after" the original, so Rails refused to build the middleware stack. |
| 2 | the fix, from the checkout; `v1` | Booted. `doctor`: 12 ok, 0 failed (traces, span metrics, release tags, SQL masking, logs through Loki, source checkout). `slow` ranked Lobsters' own route names. `explain` from traces: no findings, correctly, since nothing crashed. |
| 3 | same code as `v2` | `repeated-queries` found a real one: a profile page reads the `keystores` table 5 times per request (2.4 ms in all), confirmed in `app/models/user.rb`. `explain --from logs` found `RecordNotFound` at `stories_controller.rb:290`, with the code and its history. `deploy-diff` reported two **latency improvements** (`GET /rss` 154 to 62 ms, `GET /search` 64 to 32 ms) between releases of identical code. |
| 4 | published `rails-observe` 0.1.1 | Booted with no middleware error. |
| 5 | fixes in the checkout; `v5` | `deploy-diff` between `v1` and `v2` gave no findings and listed the quiet endpoints it skipped, with their request counts. The example app's real seeded regression (30.6% errors, 9.3x slower) was still found. |
| 6 | published `rails-observe` 0.1.2 and toolkit 0.1.1; `v6` | `explain --from logs` listed `RecordNotFound` as "answered with HTTP 404 (a client error)" and `BadRequest` as "answered with HTTP 400 (a client error)". |

Redaction held on real data: across 231,923 events from the app there was no email address, and a failed login's `password` was
`[redacted]`.

## What it found, and what changed

| Finding | Fix | Released in |
| --- | --- | --- |
| The gem broke apps that swap `ActionDispatch::RequestId` (the app would not boot). | The middleware is inserted before `Rails::Rack::Logger`, with tests that build a real stack. | `rails-observe` 0.1.1 |
| `deploy-diff` reported "improvements" between identical releases: it ignored request volume, and an endpoint with about 3 requests per 15-second step has a nearly random p95. | An endpoint needs at least 10 requests per step in both releases, or it is skipped and listed with its numbers. | toolkit 0.1.1 |
| An exception Rails answers with a 404 on purpose was listed like a crash. | Request errors carry `http_status`, and `explain` lists server faults before client errors. | `rails-observe` 0.1.2, toolkit 0.1.1 |

After the fixes the project's own seeded-fault eval scored 13/13 on an idle machine. The first two attempts scored 8/13 and 12/13 because
the host was busy during the baseline or control phase; the toolkit from before the fixes scored the same 12/13 on the same recorded
data, so that was the environment, not the change.

## What this does not show

One app, in development mode, with generated data, a single process and SQLite. Not production traffic, not Postgres or MySQL, not
a background-job workload, and not Sentry (that adapter has still never run against a real Sentry).
