# rails-observe

Proof of concept: let AI agents use a Rails app's logs, traces, metrics and errors to
triage and pinpoint issues with the app's full context, while staying **read-only**.

- `gems/rails-observe`: in-app gem that enriches telemetry (release tags, SQL spans, structured events, exception context). Its [CONTRACT.md](gems/rails-observe/CONTRACT.md) is what the toolkit relies on.
- `gems/rails-observe-toolkit`: read-only access to Tempo, Prometheus, Loki and Sentry: adapters, analyzers, a CLI, an MCP server, and `investigate`, where a model concludes from cited evidence and an incident memory recognises repeats.
- `examples/ecommerce`: Rails 8.1 example app (Docker, OpenTelemetry, Tempo, Prometheus, Loki, Grafana, Kamal). It is the testbed.

Design decisions are in [docs/adr](docs/adr) (see its [index](docs/adr/README.md)); the phased plan is in [docs/plan.md](docs/plan.md).

## Running the gems' tests

```sh
docker compose run --rm gems      # rails-observe (in-app)
docker compose run --rm toolkit   # rails-observe-toolkit
```

## Installing the toolkit

The toolkit (alpha) is a gem that runs on its own, outside your app, once it is published to rubygems.org ([releasing](docs/releasing.md)):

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
