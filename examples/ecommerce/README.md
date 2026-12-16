# Ecommerce

Rails 8.1 example app. Everything runs in Docker; no local Ruby or Rails needed.

## Development

```sh
docker compose up -d              # app + Tempo + Prometheus + Loki + Alloy (ships logs to Loki) + Grafana
docker compose exec web bin/rails console
docker compose down               # add -v to also delete the stored traces, metrics and logs
```

| Service    | URL                   |
| ---------- | --------------------- |
| App        | http://localhost:3000 |
| Grafana    | http://localhost:3001 |
| Prometheus | http://localhost:9090 |
| Loki       | http://localhost:3100 |

In Grafana, open **Explore → Tempo** to search traces, **Explore → Prometheus**
and query `traces_spanmetrics_calls_total` for request rate by span, or **Explore → Loki** for the app's JSON events.
Tempo and Loki can take a few minutes after a cold start to report ready.

First time here? The [Quickstart](../../README.md#quickstart) walks from this stack to a diagnosis with the toolkit.

## Testbed: seeded faults

The app is a small shop (products, orders, coupons) used as the testbed for
[rails-observe](../../README.md). It can misbehave on demand, so the toolkit has failures with
known causes to find. Faults are off by default (see [ADR 0007](../../docs/adr/0007-seeded-faults-as-testbed-and-evals.md)).

```sh
docker compose exec web bin/rails db:seed            # 250k products, 500 orders (about 25 s)
docker compose exec web bin/faults on n_plus_one     # no restart needed; `off` to undo, `list` to see state
docker compose exec web bin/traffic --duration 60    # request mix, prints p50/p95 per endpoint
```

| Fault | Simulates | Healthy → faulty | Find it in Tempo (TraceQL) |
| --- | --- | --- | --- |
| `n_plus_one` | missing eager load in `GET /orders` | p50 27 → 275 ms | `{ name =~ "SELECT.*" } \| count() > 20` |
| `slow_query` | release adding a popularity sort to `GET /products` | p50 18 → 76 ms | `{ span.db.statement =~ ".*SUM.order_items.*" && duration > 20ms }` |
| `slow_checkout` | slow third-party tax call in `POST /orders` | p50 31 → 405 ms | `{ name =~ ".*tax_calculator.*" && duration > 300ms }` |
| `coupon_crash` | missing nil guard for unknown coupon codes | 0 → ~25% of `POST /orders` return 500 | `{ status = error }` (the span carries the `NoMethodError` and stack trace) |

Numbers are from a development container and vary by machine. In Grafana, the same signals are in
Explore → Prometheus, for example
`histogram_quantile(0.95, sum by (le, span_name) (rate(traces_spanmetrics_latency_bucket[5m])))`.
Queries are also spans: the `rails-observe` gem turns each SQL statement into a span, because
OpenTelemetry Ruby has no SQLite driver instrumentation.

### Simulating a deploy

Every span and event carries the release (`GIT_SHA`, default `dev`). Recreating the container with a new
value and a fault looks like a bad release to the toolkit, with a before and after to compare:

```sh
GIT_SHA=v1 docker compose up -d --force-recreate web && docker compose exec web bin/traffic --duration 30
GIT_SHA=v2 FAULTS=slow_checkout docker compose up -d --force-recreate web && docker compose exec web bin/traffic --duration 30
```

```promql
histogram_quantile(0.95, sum by (le, service_version) (rate(traces_spanmetrics_latency_bucket{span_name="POST /orders"}[15m])))
```

## Observability

Rails is instrumented with OpenTelemetry through the `rails-observe` gem (`gems/rails-observe`,
configured in `config/initializers/rails_observe.rb` and `config/environments/*.rb`)
and exports traces over OTLP to Tempo. Tempo derives span and service-graph
metrics and remote-writes them to Prometheus. Grafana reads from both.
The SDK only loads when `OTEL_EXPORTER_OTLP_ENDPOINT` is set.
See [ADR 0001](docs/adr/0001-observability-stack.md) for the reasoning.

## Structured logs

Rails 8.1 `Rails.event` events are written as one JSON line each, with the request id and,
when tracing is on, the `trace_id` of the matching trace. Production prints them on STDOUT
(`bin/kamal logs`); development writes `log/events.jsonl`:

```sh
tail -f log/events.jsonl | jq
```

Emit your own domain events from anywhere in the app:

```ruby
Rails.event.notify("order.placed", order_id: order.id, total_cents: order.total_cents)

Rails.event.tagged("checkout") do
  Rails.event.notify("payment.authorized", order_id: order.id)
end
```

See [ADR 0002](docs/adr/0002-structured-event-logging.md) for conventions and trade-offs.

## Deployment (Kamal)

The app and the observability stack deploy together; set the server IP in
`config/deploy.yml` (`servers` and each accessory `host`) first.

```sh
export GRAFANA_ADMIN_PASSWORD=...
bin/kamal setup                   # first deploy: boots accessories and the app
bin/kamal deploy                  # later deploys
bin/kamal accessory reboot tempo  # after changing observability/*.yaml
```

Prometheus and Grafana listen on the server's localhost only. Reach them with:

```sh
ssh -L 3001:localhost:3001 -L 9090:localhost:9090 root@<server>
```
