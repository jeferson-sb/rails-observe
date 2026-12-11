# 0001. Observability with OpenTelemetry, Tempo, Prometheus and Grafana

Date: 2026-12-10
Status: Accepted

## Context

We want distributed traces and request metrics for the Rails app, in development
(Docker Compose) and in production (Kamal on a single host). The stack should be
open source and self-hosted, and add as few moving parts as possible.

## Decision

- **Instrumentation:** OpenTelemetry Ruby SDK with `opentelemetry-instrumentation-all`,
  exporting OTLP/HTTP. Configuration is via standard `OTEL_*` env vars, and the SDK
  loads only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set (tests and one-off tasks stay quiet).
- **Traces:** the app sends OTLP straight to Grafana Tempo (local storage).
- **Metrics:** Tempo's metrics-generator (span-metrics and service-graphs) derives
  request rate, error and latency metrics from spans and remote-writes them to Prometheus.
  Prometheus also scrapes Tempo itself.
- **UI:** Grafana with provisioned Tempo and Prometheus datasources, linked for
  service maps, trace-to-metrics and exemplars.
- **Deployment:** Tempo, Prometheus and Grafana run as Kamal accessories on the app's
  host. The config files in `observability/` are shared by `compose.yaml` and Kamal.
  Compose network aliases match Kamal's `ecommerce-<accessory>` container names so the
  same files resolve in both environments.

## Alternatives considered

- **OpenTelemetry Collector between app and Tempo.** The usual choice at scale (batching,
  fan-out, tail sampling), but one more container and config with no benefit for a single
  service. Revisit when we add services, need sampling, or want logs and metrics pipelines.
- **OTel metrics SDK in Rails.** The Ruby metrics SDK and instrumentation coverage are
  still thin; span-derived metrics give RED metrics now with no app code.
- **Yabeda or prometheus-client for runtime metrics.** Would add Puma and GC metrics
  but is a separate pipeline; deferred until there is a need.
- **Hosted backends (Grafana Cloud, etc.).** Avoids operating the stack, but not wanted for
  this example app.

## Consequences

- Application metrics exist only for traced operations; Puma queue depth, GC and process
  metrics are not collected yet.
- Everything shares one server's CPU, memory and disk. Tempo keeps 14 days of blocks and
  Prometheus 15 days of samples on local disk, so size the host disk accordingly.
- Accessories run as root to write to Kamal-created data directories. Tighten this by
  chowning the data directories to each image's user (Tempo 10001, Prometheus 65534,
  Grafana 472) and removing `options: user: root`.
- Prometheus and Grafana are bound to the server's localhost; access is via SSH tunnel.
  Exposing Grafana publicly needs a reverse proxy with TLS.
- The Tempo `block_retention` (336h) is the only retention knob for traces; changing it
  needs `kamal accessory reboot tempo`.
