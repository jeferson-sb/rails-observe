# Trial: rails-observe on Lobsters

A second real app, to find out what breaks outside the example app. [Lobsters](https://github.com/lobsters/lobsters) (Rails 8.1,
Ruby 4.0, SQLite, Solid Queue) was chosen because it needs the same Rails minor as the gem and no Postgres or Redis.

**Nothing in the Lobsters checkout is edited.** Its `AGENTS.md` forbids LLM contributions to the project, and this is a local
experiment that sends nothing back to them, so the lab keeps its tree untouched: a wrapper Gemfile loads theirs and adds
`rails-observe`, a tiny gem in `observe_lab/` sets the options from environment variables, and the only files created in their
checkout are the ones their own `bin/setup` makes (`config/database.yml`, the credentials, the databases), all git-ignored.

## Repeat it

The example stack must be running (`cd examples/ecommerce && docker compose up -d`). From the monorepo root:

```sh
git clone --depth 1 https://github.com/lobsters/lobsters.git tmp/lobsters
cp tmp/lobsters/.ruby-version tmp/lobsters/Gemfile.lock trials/lobsters/
cp tmp/lobsters/config/database.yml.sample tmp/lobsters/config/database.yml
cp tmp/lobsters/.github/workflows/check/{credentials.yml.enc,master.key} tmp/lobsters/config/   # what their bin/setup does

docker build -t rails-observe-lobsters trials/lobsters
trials/lobsters/lab bundle install                     # the published rails-observe gem; LAB_LOCAL_GEM=1 uses this checkout's
trials/lobsters/lab sh -c 'bin/rails db:prepare && bin/rails fake_data'
OBSERVE_RELEASE=v1 trials/lobsters/lab serve           # background, port 3010
docker exec lobsters-lab bin/rails runner /lab/ids.rb
docker exec lobsters-lab ruby /lab/traffic.rb --duration 90
```

Then `OBSERVE_RELEASE=v2 trials/lobsters/lab serve` and more traffic to get a second release, and ask the toolkit, using its
settings file here (`--config`):

```sh
export RAILS_OBSERVE_GEM=published
bin/rails-observe --config /work/trials/lobsters/.rails-observe.yml doctor --wait 120
bin/rails-observe --config /work/trials/lobsters/.rails-observe.yml slow --limit 15
bin/rails-observe --config /work/trials/lobsters/.rails-observe.yml deploy-diff
bin/rails-observe --config /work/trials/lobsters/.rails-observe.yml explain --from logs
docker rm -f lobsters-lab
```

The lab writes its events to the example app's `log/events.jsonl` (mounted into the container), which is the file Alloy ships to Loki.

## First run, 2026-12-16 (gem 0.1.0 from the local checkout with the fix below, toolkit 0.1.0 from rubygems.org)

| What | Result |
| --- | --- |
| Boot | **Failed at first**, see finding 1. Fixed, then booted. |
| `doctor` | 12 ok, 0 warn: traces, span metrics, release tags, SQL masking, logs through Loki, source checkout. |
| Redaction | 231,923 events: no email address in any; a failed login's `password` was `[redacted]`. |
| `slow` | Ranked Lobsters' routes by their own names (`GET /s/:id(/:title)`, `GET /~:username`). |
| `repeated-queries` | Found a real one: a profile page reads `keystores` 5 times per request (the user's counters), 2.4 ms in all. Confirmed in `app/models/user.rb`. Nothing on the other pages. |
| `explain --from logs` | Found `RecordNotFound` at `stories_controller.rb:290` with the code and its history. |
| `deploy-diff`, v1 against v2 (identical code) | Reported two "latency improvements", see finding 2. |

### Findings

1. **A bug in the gem (fixed in `rails-observe` 0.1.1, released the same day).** Lobsters replaces `ActionDispatch::RequestId` with a subclass of its own
   (`middleware.swap`). The gem inserted its request-context middleware "after `ActionDispatch::RequestId`", so Rails raised
   `No such middleware to insert after` when it built the stack, and the app did not boot. 0.1.0 on rubygems.org has this bug.
   Fixed by inserting before `Rails::Rack::Logger`, with tests that build a real stack, including the swapped case. Lobsters boots on the published 0.1.1.
2. **`deploy-diff` ignores how much traffic an endpoint had.** `GET /rss` (about 0.2 requests/s, so roughly 3 requests per
   15-second step) went "from 154 ms to 62 ms", and `GET /search` similarly, between two releases of identical code. The per-step p95
   of a handful of requests is close to noise, and the analyzer only requires 3 steps per release, not a number of requests. **Fixed (toolkit, unreleased):** an endpoint now needs at least
   10 requests per step in both releases, or it is skipped and listed in the limits with its numbers. Rechecked on the same data: Lobsters'
   identical releases give no findings, and the example app's real regression (30.6% errors, 9.3x slower) is still found.
3. **Exceptions Rails answers as 4xx look like crashes.** The `RecordNotFound` is a 404 that Lobsters is built to return; the
   report lists it like a server fault. The in-app gem does not record the HTTP status the exception maps to, so the toolkit cannot
   tell them apart, and traces show nothing (a 404 is not a span error), so `explain` from traces said "No findings" while logs
   found it. **Fixed (gem and toolkit, unreleased):** the gem records `http_status` on request errors and `explain` lists
   server faults before client errors, saying "answered with HTTP 404 (a client error)". Rechecked on Lobsters.
