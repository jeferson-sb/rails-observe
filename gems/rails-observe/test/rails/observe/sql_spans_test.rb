require "test_helper"
require "opentelemetry/sdk"

class Rails::Observe::SqlSpansTest < ActiveSupport::TestCase
  Connection = Struct.new(:adapter_name)

  def tracer_with_exporter
    exporter = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
    provider = OpenTelemetry::SDK::Trace::TracerProvider.new
    provider.add_span_processor(OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(exporter))
    [ provider.tracer("test"), exporter ]
  end

  test "records a client span named after the operation and table, with db attributes" do
    tracer, exporter = tracer_with_exporter
    sql_spans = Rails::Observe::SqlSpans.new(tracer: tracer)
    sql = 'SELECT "products".* FROM "products" WHERE "products"."category" = ? ORDER BY "products"."name" LIMIT ?'

    sql_spans.record(payload: { sql: sql, name: "Product Load", connection: Connection.new("SQLite") }, duration_ms: 12.5)

    span = exporter.finished_spans.sole
    assert_equal "SELECT products", span.name
    assert_equal :client, span.kind
    assert_equal "sqlite", span.attributes["db.system"]
    assert_equal "SELECT", span.attributes["db.operation"]
    assert_equal "products", span.attributes["db.sql.table"]
    assert_equal sql, span.attributes["db.statement"]
    assert_in_delta 12.5, (span.end_timestamp - span.start_timestamp) / 1_000_000.0, 0.5
  end

  test "the recorded statement never contains the literal values Rails put in the SQL" do
    tracer, exporter = tracer_with_exporter
    sql_spans = Rails::Observe::SqlSpans.new(tracer: tracer)
    sql = %(SELECT "users".* FROM "users" WHERE "email" = 'ana@example.com' AND "id" = 42 /*controller='users'*/)

    sql_spans.record(payload: { sql: sql, name: "User Load" }, duration_ms: 1)

    span = exporter.finished_spans.sole
    assert_equal 'SELECT "users".* FROM "users" WHERE "email" = ? AND "id" = ?', span.attributes["db.statement"]
    assert_equal "SELECT users", span.name
    assert_not_includes span.attributes.values.map(&:to_s).join(" "), "ana@example.com"
  end

  test "names INSERT and UPDATE spans after their target table" do
    tracer, exporter = tracer_with_exporter
    sql_spans = Rails::Observe::SqlSpans.new(tracer: tracer)

    sql_spans.record(payload: { sql: 'INSERT INTO "orders" ("total_cents") VALUES (?)', name: "Order Create" }, duration_ms: 1)
    sql_spans.record(payload: { sql: 'UPDATE "orders" SET "status" = ? WHERE "orders"."id" = ?', name: "Order Update" }, duration_ms: 1)

    assert_equal [ "INSERT orders", "UPDATE orders" ], exporter.finished_spans.map(&:name)
  end

  test "skips cached queries, schema lookups and transaction statements" do
    tracer, exporter = tracer_with_exporter
    sql_spans = Rails::Observe::SqlSpans.new(tracer: tracer)

    sql_spans.record(payload: { sql: "SELECT 1", name: "Product Load", cached: true }, duration_ms: 1)
    sql_spans.record(payload: { sql: "PRAGMA table_info(products)", name: "SCHEMA" }, duration_ms: 1)
    sql_spans.record(payload: { sql: "begin transaction", name: "TRANSACTION" }, duration_ms: 1)

    assert_empty exporter.finished_spans
  end

  test "truncates very long statements" do
    tracer, exporter = tracer_with_exporter
    sql_spans = Rails::Observe::SqlSpans.new(tracer: tracer)
    sql = "SELECT * FROM products WHERE id IN (#{(1..2_000).to_a.join(', ')})"

    sql_spans.record(payload: { sql: sql, name: "Product Load" }, duration_ms: 1)

    assert_operator exporter.finished_spans.sole.attributes["db.statement"].length, :<=, Rails::Observe::SqlSpans::MAX_STATEMENT_LENGTH
  end
end
