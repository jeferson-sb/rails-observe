# rails-observe

let AI agents use a Rails app's logs, traces, metrics and errors to
triage and pinpoint issues with the app's full context, while staying **read-only**.

- `gems/rails-observe`: in-app gem that enriches telemetry (release tags, SQL spans, structured events, exception context). Its [CONTRACT.md](gems/rails-observe/CONTRACT.md) is what the toolkit relies on.
- `gems/rails-observe-toolkit`: read-only access to Tempo, Prometheus, Loki and Sentry: adapters, analyzers, a CLI, an MCP server, and `investigate`, where a model concludes from cited evidence and an incident memory recognises repeats.
- `examples/ecommerce`: Rails 8.1 example app (Docker, OpenTelemetry, Tempo, Prometheus, Loki, Grafana, Kamal). It is the testbed.

Design decisions are in [docs/adr](docs/adr) (see its [index](docs/adr/README.md)); the phased plan is in [docs/plan.md](docs/plan.md).

<img width="841" height="844" alt="Screenshot 2026-12-11 at 16 42 04" src="https://github.com/user-attachments/assets/bd3ee1f5-efa4-48aa-af36-020704cb9bd5" />


## Quickstart

Try it on the example app in about ten minutes, most of it waiting for traffic. You need Docker (with Compose) and Git, and no
Ruby: the toolkit runs from its published gem inside a container.

**1. Start the example app and its observability stack** (the first run pulls the images):

```sh
git clone https://github.com/jeferson-sb/rails-observe
cd rails-observe/examples/ecommerce
docker compose up -d                       # the app, Tempo, Prometheus, Loki, Alloy and Grafana
docker compose exec web bin/rails db:seed  # example data, about 15 s
```

**2. Give it two releases to compare:** a healthy `v1`, then a `v2` with two bugs (a crash on unknown coupon codes and a slow
tax call at checkout). Each `bin/traffic` run waits for the app to boot, then sends a minute of requests:

```sh
GIT_SHA=v1 docker compose up -d --force-recreate web
docker compose exec web bin/traffic --duration 60

GIT_SHA=v2 FAULTS=coupon_crash,slow_checkout docker compose up -d --force-recreate web
docker compose exec web bin/traffic --duration 60
```

**3. Ask the toolkit what went wrong.** From the repository root:

```sh
cd ../..
export RAILS_OBSERVE_GEM=published   # run the gem from rubygems.org (installed on first use, in a container)
bin/rails-observe doctor --wait 300  # are the backends up, and is the data usable? Tempo and Loki can take a few minutes after a cold start
bin/rails-observe deploy-diff        # what got worse between v1 and v2
bin/rails-observe explain            # the failing requests: the exception, the code, who changed it
```

`deploy-diff` should report that `POST /orders` went from 0% errors on `v1` to about 30% on `v2`, with p95 latency about 9x
higher, and `explain` should name the `NoMethodError` in `PlaceOrder#discount_percent` and show the lines around it, read from your
checkout (trimmed):

```text
1. [exception] NoMethodError "undefined method 'percent_off' for nil" raised in PlaceOrder#discount_percent
   (app/services/place_order.rb:43), in 10 of 10 failed request(s) examined, release v2.
     call path: app/services/place_order.rb:43 PlaceOrder#discount_percent  <-  app/services/place_order.rb:20 PlaceOrder#call  <-  ...
     code (app/services/place_order.rb, read from working tree):
         43 |       return coupon.percent_off if Fault.active?(:coupon_crash)
```

Numbers vary by machine. Other commands to try: `slow`, `self-time "POST /orders"`, `explain --from logs`, `help`.

**4. Optional: let a model investigate.** `investigate` has a model gather evidence with the same read-only tools and conclude with
ranked, cited hypotheses. It needs a Gemini API key (a free one from Google AI Studio works) and sends the example app's findings, which
are fake data, to Google ([ADR 0018](docs/adr/0018-investigation-loop-and-llm-providers.md)):

```sh
export GEMINI_API_KEY=...            # your key; it is passed to the container by name, never written to a file
bin/rails-observe investigate "why is checkout failing?"
```

**5. Clean up:** `cd examples/ecommerce && docker compose down -v`.

To let an AI agent use the tools instead of you, see [the MCP server](#using-the-cli-from-this-repository) below. To point the toolkit
at your own Tempo, Prometheus, Loki or Sentry, see [the toolkit README](gems/rails-observe-toolkit/README.md#install).

## Running the gems' tests

```sh
docker compose run --rm gems      # rails-observe (in-app)
docker compose run --rm toolkit   # rails-observe-toolkit
```

## Installing

Both gems are alpha releases on rubygems.org. The in-app gem goes in your Rails 8.1 app's Gemfile (`gem "rails-observe"`, see its
[README](gems/rails-observe/README.md)). The toolkit runs on its own, outside your app, with Ruby 3.3 or newer:

```sh
gem install rails-observe-toolkit
rails-observe help
```

## Using the CLI from this repository

With the example stack running, no local Ruby needed:

```sh
bin/rails-observe doctor          # are the backends up, and is the data usable?
bin/rails-observe slow            # slowest endpoints
bin/rails-observe deploy-diff     # what got worse between the two newest releases
bin/rails-observe explain         # failing requests: the exception, the code, who changed it
bin/rails-observe investigate "why is checkout failing?"   # needs GEMINI_API_KEY; ADR 0018
bin/rails-observe help
```

To let an AI agent use the same analyzers, register the MCP server (six read-only tools, see
[ADR 0015](docs/adr/0015-mcp-server.md)) with your MCP client, for example in Claude Code's `.mcp.json`:

```json
{ "mcpServers": { "rails-observe": { "command": "/path/to/rails-observe/bin/rails-observe", "args": ["mcp"] } } }
```

(With the gem installed, the command is just `rails-observe`, with `--config` pointing at your settings file.)

See the [toolkit README](gems/rails-observe-toolkit/README.md#cli) and [ADR 0014](docs/adr/0014-cli.md). Output is redacted by default ([ADR 0017](docs/adr/0017-redaction.md)).

## Running the evals

Do the analyzers find the faults the example app can inject, and only those? One command boots the example app
as a series of releases, gives them traffic and scores the toolkit (about 13 minutes; it recreates the app's
container and restores it at the end):

```sh
bin/eval
```

See [ADR 0013](docs/adr/0013-seeded-fault-evals.md). Exit status: 0 all pass, 1 a check failed, 2 a check could not
be decided, 3 setup failed. Results land in `tmp/eval/<run id>/`.

To score what a **model** concludes from that recorded run (needs `GEMINI_API_KEY` exported in your shell; it sends the example
app's findings to the provider and costs tokens), without redoing the 15 minutes of traffic:

```sh
bin/eval-investigate        # the newest recorded run, usable for 6 hours
EVAL_SCENARIOS="coupon_crash control" bin/eval-investigate   # only some, to fit a small request quota
```

A full run is about 40 model requests, so a free tier's daily quota may not cover it.

For each seeded fault the leading hypothesis must cite the finding that shows it, the healthy control must not be blamed, and a
confirmed incident must be recalled on a repeat. A provider error makes a check inconclusive, never a pass.

## Running the example app

No local Ruby needed; see [examples/ecommerce/README.md](examples/ecommerce/README.md).

```sh
cd examples/ecommerce && docker compose up -d
```
