# Telemetry enrichment from the rails-observe gem: release tags, SQL spans, structured JSON
# events and exception context. Where events are written is set per environment
# (config/environments/*.rb). OpenTelemetry tracing turns on when OTEL_EXPORTER_OTLP_ENDPOINT is set.
Rails.application.configure do
  config.rails_observe.service_name = "ecommerce"

  # App-defined notifications that should also appear as spans.
  config.rails_observe.notification_spans = %w[tax_calculator.ecommerce]
end
