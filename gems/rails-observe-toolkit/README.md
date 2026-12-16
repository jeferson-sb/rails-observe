# rails-observe-toolkit

> **Alpha release.** The CLI output, the MCP tool schemas and the settings file may change between `0.x` versions; the
> [changelog](https://github.com/jeferson-sb/rails-observe/blob/main/gems/rails-observe-toolkit/CHANGELOG.md) lists every change.

The out-of-process half of rails-observe: it reads an app's telemetry from Tempo (traces), Prometheus (metrics), Loki (logs) and
Sentry (errors), and never changes anything except its own incident memory and, if configured, an audit log of its own requests. Datadog and others would be further adapters. It has no
dependency on Rails. Three gems are loaded only by the commands that need them: `mcp` (the MCP server), `ruby_llm` (`investigate`) and
`sqlite3` (the incident memory).

What exists today:

- the **transport layer**: GET-only, allowlisted, bounded requests ([ADR 0009](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0009-read-only-transport-layer.md));
- **adapters** for Tempo, Prometheus, Loki and Sentry, behind one capability-based interface, returning normalized value objects
  ([ADR 0002](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0002-capability-based-backend-interface.md), [0010](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0010-tempo-and-prometheus-adapters.md),
  [0019](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0019-logs-backend-and-exception-sources.md), [0020](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0020-sentry-as-the-errors-backend.md));
- **analyzers** that turn adapter data into findings with evidence and limits
  ([ADR 0011](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0011-analyzers-report-findings-with-evidence-and-limits.md)), including an **exception explainer** that reads
  the failing code from a local checkout ([ADR 0016](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0016-exception-explainer-and-source-access.md)) and takes its exceptions
  from traces, logs or Sentry;
- a **CLI**, `rails-observe`, one command per analyzer plus `doctor` ([ADR 0014](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0014-cli.md));
- an **MCP server** that serves all of it to an AI agent as read-only tools ([ADR 0015](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0015-mcp-server.md));
- **redaction** over every output ([ADR 0017](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0017-redaction.md));
- an **investigation loop** and **incident memory** ([ADR 0018](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0018-investigation-loop-and-llm-providers.md),
  [ADR 0005](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0005-incident-memory.md)): `investigate` has a model gather evidence with the read-only tools and conclude with
  ranked hypotheses that cite it; `feedback` and `incidents` manage what it remembers.

## Install

Ruby 3.3 or newer. The toolkit runs on its own, outside your Rails app:

```sh
gem install rails-observe-toolkit
rails-observe help
```

or in a Gemfile of your own (not your app's), with `bundle exec rails-observe`. Point it at your backends with a
`.rails-observe.yml` (see the example under [CLI](#cli)) or the `TEMPO_URL`, `PROMETHEUS_URL` and `LOKI_URL` variables, then check
the setup with `rails-observe doctor`.

## CLI

```sh
rails-observe doctor                                  # are the backends up, and is the data usable?
rails-observe slow --window 1h                        # slowest endpoints
rails-observe deploys --window 6h                     # releases seen, oldest first
rails-observe deploy-diff --evidence                  # two newest releases: what got slower or started failing
rails-observe self-time "POST /orders" --min-duration-ms 300
rails-observe repeated-queries "GET /orders" --release v4
rails-observe explain --endpoint "POST /orders"       # failing requests: the exception, the code, who changed it
rails-observe explain --from logs                     # the same, from the app's exception.reported events in Loki
rails-observe explain --from sentry                   # the same, from Sentry's most frequent unresolved issues
rails-observe slow --json                             # the same facts for programs
rails-observe mcp                                     # serve the analyzers to an AI agent (see below)
rails-observe investigate "why is checkout failing?"  # a model investigates with the tools above (see below)
rails-observe feedback 12 confirm --cause "missing index" --resolution "PR 481"
rails-observe incidents                               # what the memory holds
```

### `investigate`

A model (any provider the `ruby_llm` gem supports; Gemini first) is given the read-only tools the MCP server offers, gathers
evidence, and then answers a second time, without tools, from the numbered evidence alone. Each finding gets an id (`F1`,
`F2`, ...), and the answer is a `Diagnosis`: ranked hypotheses with a confidence, the evidence ids that support or contradict
each, what would confirm it, suggested actions (recommendations; nothing runs them), the queries run and what could not be
checked. The checks are code: a citation that is not in the evidence is removed and reported, a hypothesis that cites
nothing is shown as a guess, and `high` confidence needs two pieces of evidence.

```
1. [high] Unknown coupon crashes checkout
   percent_off is called on nil when the coupon code is not found.
   supports  F2: NoMethodError "undefined method 'percent_off' for nil" raised in PlaceOrder#discount_percent ...
   to confirm: reproduce with an unknown coupon
   suggested (not run by this tool):
     - guard the nil coupon in PlaceOrder#discount_percent
```

Findings are sent to the provider, so nothing runs unless the settings say so: an `llm:` section is required, and `investigate`
works only for the services in `llm.allowed_services`. The key is read from the environment variable named in
`llm.api_key_env`, never from the file. Everything the model sees and says passes through the redaction policy first
(ADR 0017), but that is pattern matching, so keep `allowed_services` to apps whose telemetry you are happy to send.

Each investigation with a hypothesis is remembered in a SQLite file (`memory.path`, default `tmp/rails-observe-memory.sqlite3`,
the only thing the toolkit writes). Tell it whether it was right with `feedback`; a later investigation that matches by
exception fingerprint or endpoint is shown the earlier one, with its confirmed cause, as a hint, and a rejected one is
not proposed again. `--no-memory` skips both. Budgets per investigation: `max_tool_calls`, `max_rounds`, `max_total_tokens`
(checked between the two model calls, not within them).

`explain` groups the exceptions on failed requests, finds the line of the app's own code where each starts, and, with a
`source_root` set, prints that code, who last changed it and the file's recent history (ADR 0016):

```
1. [exception] NoMethodError "undefined method 'percent_off' for nil" raised in PlaceOrder#discount_percent (app/services/place_order.rb:43), in 10 of 10 failed request(s) examined.
     call path: app/services/place_order.rb:43 PlaceOrder#discount_percent  <-  app/services/place_order.rb:20 PlaceOrder#call  <-  ...
     code (app/services/place_order.rb, read from commit 76385ec4faa4):
       > 43 |       return coupon.percent_off if Fault.active?(:coupon_crash)
     last changed: Ana Dev on 2026-12-10 in 766b37070784: "Handle coupon codes when placing an order"
```

When the release is a commit the checkout has, the code is read at that commit, so a local edit changes nothing; otherwise
it reads the working tree and says so.

`--from logs` (or `source: "logs"` in the MCP tool) reads the gem's `exception.reported` events from Loki instead of failed requests from
Tempo, with the same grouping, fingerprint and code context (ADR 0019). `--trace` and `--endpoint` apply only to traces.
`--from sentry` reads Sentry's unresolved issues, each with the stack of its latest event and Sentry's own counts (ADR 0020). **That adapter has been
built from Sentry's documentation and tested against a fake server, never against a real Sentry.**

Settings are read from `./.rails-observe.yml`:

```yaml
service: ecommerce
backends:
  tempo:
    url: http://localhost:3200
    headers_env:                 # header name => environment variable that holds its value
      X-Scope-OrgID: TEMPO_TENANT
  prometheus:
    url: http://localhost:9090
  loki:                        # optional: the logs capability
    url: http://localhost:3100
  sentry:                      # optional: the errors capability (see ADR 0020 for what is not yet verified)
    organization: acme         # the organization slug
    project: shop              # optional project slug
    token_env: SENTRY_AUTH_TOKEN   # the variable holding a token with the event:read scope, never the token
    # url: https://de.sentry.io    # default https://sentry.io
audit_log: tmp/rails-observe-audit.jsonl
max_calls: 40
source_root: ../app            # a checkout of the app, for `explain` (relative to this file)
source_path_prefix: /rails     # where the app lives in production; file names in traces start with it
llm:                           # for `investigate`; without it nothing is ever sent to a model
  provider: gemini             # any provider the ruby_llm gem knows
  model: gemini-flash-latest
  api_key_env: GEMINI_API_KEY  # the variable that holds the key, never the key
  allowed_services: [ecommerce]  # findings are sent to the model only for these
  max_tool_calls: 12           # also max_rounds, max_total_tokens, max_output_tokens, timeout, api_base
memory:
  path: tmp/rails-observe-memory.sqlite3
redaction:                     # on by default; these only add to the built-in rules (ADR 0017)
  keys: [cpf]                  # hide the value after any key containing one of these
  patterns: ['\b\d{3}\.\d{3}\.\d{3}-\d{2}\b']   # hide anything matching (regular expressions)
  emails: true                 # false to keep email addresses visible
  logstop: false               # true, or { ip: true, phone: false }: also run the Logstop gem (`gem install logstop`; not a dependency)
```

Everything the CLI prints and the MCP server returns (findings, source lines, release names, error messages) goes
through one redaction policy: emails, tokens, passwords and credentials are replaced with `[redacted]` or `[email]`.
It is pattern matching, not a guarantee, so keep read access to the backends limited anyway.

Secrets are never in the file, only the names of the environment variables that hold them. `TEMPO_URL`,
`PROMETHEUS_URL` and `LOKI_URL` override the URLs. Exit status: 0 success, 1 a backend problem, 2 a usage or configuration problem.

From a checkout of the monorepo, `bin/rails-observe <command>` runs it in a container against the example stack, with nothing installed.

## MCP server

`rails-observe mcp` serves six read-only tools over MCP on standard input and output (see [ADR 0015](https://github.com/jeferson-sb/rails-observe/blob/main/docs/adr/0015-mcp-server.md)):
`list_releases`, `slowest_endpoints`, `compare_releases`, `self_time_breakdown`, `repeated_queries` and `explain_exceptions`.
Register it with an MCP client such as Claude Code:

```json
{
  "mcpServers": {
    "rails-observe": { "command": "rails-observe", "args": ["--config", "/path/to/.rails-observe.yml", "mcp"] }
  }
}
```

Without `--config` the server reads `.rails-observe.yml` from the directory the client starts it in. (In the monorepo,
`bin/rails-observe` runs the same server in a container against the example stack.)

What an agent can and cannot do: it can only call these six tools, with a window, a service, a release, an endpoint, a trace id
and a few bounded numbers. There is no argument that takes a query, a path or a command, undeclared arguments are errors, every
request to Tempo and Prometheus is a `GET`, each tool call has its own call budget, and every result is marked as untrusted data
and capped in size. Failures come back as tool errors, never as crashes.

## Analyzers

```ruby
metrics = Toolkit::Adapters::Prometheus.new(prometheus_client)
traces = Toolkit::Adapters::Tempo.new(tempo_client)
window = Transport::TimeWindow.last(3600)

Toolkit::Analyzers::SlowestEndpoints.new(metrics: metrics).call(window: window, service: "ecommerce")
Toolkit::Analyzers::DeployComparison.new(metrics: metrics).call(window: window, service: "ecommerce")   # two newest releases
Toolkit::Analyzers::SelfTime.new(traces: traces).for_endpoint(window: window, endpoint: "POST /orders", release: "v4", min_duration_ms: 300)
Toolkit::Analyzers::RepeatedQueries.new(traces: traces).for_endpoint(window: window, endpoint: "GET /orders", release: "v4")
```

Each returns a `Report` with `findings` and `limits`. A finding is a sentence stating what the data shows, the
numbers behind it, and the exact queries that produced them:

```
[error_rate_increase] POST /orders error rate rose from 0.0% on v3-cccc333 to 19.6% on v4-dddd444.
[latency_regression]  POST /orders p95 latency rose from 60 ms on v3-cccc333 to 496 ms on v4-dddd444 (8.3x), and v4-dddd444 first appeared at 22:30:10Z.
[self_time_hotspot]   Across 5 traces of POST /orders (406 ms each on average), 87.1% of the time (354 ms per request) is spent in tax_calculator.ecommerce itself ...
[repeated_query]      Across 5 traces of GET /orders, `SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = ?` ran 50 times per request ...
```

`limits` is what could not be checked ("too few samples", "no traces matched", "only one release seen"). `deploy-diff` also skips an endpoint
with fewer than 10 requests per 15-second step in either release (`--min-requests-per-step`) and lists it here, because a percentile over a
handful of requests is noise: on a second app, two releases of identical code differed 2.5x on an endpoint with about 3 requests a step.
An empty report with limits means "unknown", never "all fine". `report.to_h` is JSON-ready.

## Adapters

```ruby
tempo = Toolkit::Adapters::Tempo.new(tempo_client)
prometheus = Toolkit::Adapters::Prometheus.new(prometheus_client)
loki = Toolkit::Adapters::Loki.new(loki_client)
sentry = Toolkit::Adapters::Sentry.new(sentry_client, project: "shop")

window = Transport::TimeWindow.last(3600)

# traces: filters, not TraceQL
summaries = tempo.search_traces(window: window, service: "ecommerce", endpoint: "POST /orders", release: "v2", errors_only: true)
trace = tempo.get_trace(summaries.first.id)
trace.root.events.first.attributes["exception.type"]   # => "NoMethodError"

# metrics: filters and group_by, not PromQL
latency_by_release = prometheus.latency(window: window, group_by: [ :release ], endpoint: "POST /orders")   # p95 in ms
prometheus.error_rate(window: window, group_by: [ :release ])                                             # 0..1
prometheus.throughput(window: window)                                                                       # req/s

# deploys: first appearance of each release
prometheus.list_deploys(window: window).map { |d| [ d.release, d.first_seen_at ] }

# logs (Loki): the app's structured events; filters, not LogQL
loki.search_logs(window: window, service: "ecommerce", event: "exception.reported", limit: 50)   # => [LogEvent]

# errors (Sentry): unresolved issues, and the stack of one of their events
issues = sentry.list_issues(window: window, release: "v2")
sentry.get_event(issue_id: issues.first.id).frames.first   # => { path:, line:, label:, in_app: }   (newest frame first)
```

Each series carries the exact `query` that produced it. Backends that lack a capability raise
`Toolkit::Unsupported`; check `adapter.supports?(:traces)` first.

### What the backends must provide

- Tempo with its **metrics-generator** on, writing span metrics to Prometheus with `service.version` as a
  dimension (see the example app's `observability/tempo.yaml`). Without it, release filters and `list_deploys`
  return nothing.
- Telemetry shaped as in the in-app gem's [CONTRACT.md](https://github.com/jeferson-sb/rails-observe/blob/main/gems/rails-observe/CONTRACT.md).
- For logs, Loki holding the gem's JSON events with `service`, `release` and `event` as labels (see the example app's
  `observability/alloy.alloy`). For Sentry, a token with the `event:read` scope.

## Transport

```ruby
require "rails_observe/toolkit"

Toolkit = RailsObserve::Toolkit
Transport = Toolkit::Transport

audit = Transport::AuditLog.to_file("audit.jsonl")
budget = Transport::CallBudget.new(max_calls: 30)   # share one across the clients of an investigation

tempo = Toolkit::Tempo::Client.build(url: "http://localhost:3200", audit_log: audit, budget: budget)
prometheus = Toolkit::Prometheus::Client.build(url: "http://localhost:9090", audit_log: audit, budget: budget)

window = Transport::TimeWindow.last(3600)   # every query needs a window

tempo.search(query: '{ resource.service.name = "ecommerce" && duration > 300ms }', window: window, limit: 10)
tempo.trace("5b8aa5a2d2c872e8321cf37308d69df2")
prometheus.query(expression: "up")
prometheus.query_range(expression: 'sum(rate(traces_spanmetrics_calls_total[1m]))', window: window, step: 60)
```

Both clients return the backend's parsed JSON. Credentials or a tenant go in `headers:`
(`Toolkit::Tempo::Client.build(url:, headers: { "X-Scope-OrgID" => "acme" })`), never in the URL.

### Guarantees

- Only `GET`, and only the endpoints in each client's `ALLOWLIST`; anything else raises
  `ForbiddenRequest` before any network access.
- Timeouts, a response size limit (5 MB by default), no redirects, one retry for connection failures
  and 502/503/504.
- Queries without a window, over-long windows, too many results or points, or oversized queries raise
  `InvalidQuery` locally.
- Every call is counted against the budget and written to the audit log (never with headers).

Defaults are in `Transport::Limits.default`; override with `Limits.default.with(read_timeout: 5)`.

### Errors

`RailsObserve::Toolkit::Error` is the base. `InvalidQuery` is refused locally, `QueryRejected` is the
backend refusing the query (the message is the backend's own, for example a TraceQL parse error), and
`Transport::*` covers the network and HTTP (`RequestTimeout`, `ConnectionFailed`, `ResponseTooLarge`,
`HttpError`, `NotFound`, `BudgetExceeded`, `ForbiddenRequest`, `InvalidResponse`).

## Development

No local Ruby needed. From the monorepo root:

```sh
docker compose run --rm toolkit                       # unit tests (they use a fake HTTP server on localhost)
docker compose run --rm toolkit bundle exec rubocop
```

Integration tests run against the example app's Tempo and Prometheus. Start that stack
(`cd examples/ecommerce && docker compose up -d`, plus some traffic with `bin/traffic`), then:

```sh
docker run --rm --network ecommerce_default \
  -v "$PWD":/work -v rails-observe_toolkit_bundle:/usr/local/bundle -w /work/gems/rails-observe-toolkit \
  -e TEMPO_URL=http://ecommerce-tempo:3200 -e PROMETHEUS_URL=http://ecommerce-prometheus:9090 \
  ruby:3.4.13 sh -c "bundle install --quiet && bundle exec rake test:integration"
```

They skip themselves when `TEMPO_URL` and `PROMETHEUS_URL` are not set.
