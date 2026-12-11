require "test_helper"

# Runs against a real Tempo and Prometheus (the example app's observability stack) and skips
# itself when they are not configured. See the README for the command.
class LiveBackendsTest < Minitest::Test
  def setup
    @tempo_url = ENV["TEMPO_URL"]
    @prometheus_url = ENV["PROMETHEUS_URL"]
    skip "set TEMPO_URL and PROMETHEUS_URL to run the integration tests" unless @tempo_url && @prometheus_url

    @audit = StringIO.new
    @audit_log = Transport::AuditLog.new(@audit)
  end

  def tempo
    @tempo ||= Toolkit::Tempo::Client.build(url: @tempo_url, audit_log: @audit_log)
  end

  def prometheus
    @prometheus ||= Toolkit::Prometheus::Client.build(url: @prometheus_url, audit_log: @audit_log)
  end

  def last_hours(hours)
    Transport::TimeWindow.last(hours * 3600)
  end

  def eventually(seconds)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    until yield
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 1
    end
    true
  end

  # Tempo can report "not ready" for a while after it starts, so a health check waits for it.
  def test_both_backends_report_ready
    assert eventually(30) { tempo.ready? }, "Tempo did not report ready within 30 s"
    assert eventually(30) { prometheus.ready? }, "Prometheus did not report ready within 30 s"
  end

  def test_prometheus_instant_query_returns_the_scrape_targets
    envelope = prometheus.query(expression: "up")

    assert_equal "success", envelope["status"]
    assert_equal "vector", envelope.dig("data", "resultType")
    assert_includes envelope.dig("data", "result").map { |series| series.dig("metric", "job") }, "prometheus"
  end

  def test_prometheus_range_query_returns_a_matrix
    envelope = prometheus.query_range(expression: "up", window: Transport::TimeWindow.last(600), step: 60)

    assert_equal "matrix", envelope.dig("data", "resultType")
    points = envelope.dig("data", "result").first["values"]
    skip "Prometheus has collected fewer than two points yet (it was just started); try again in a few minutes" if points.size < 2

    assert_equal [ 60 ], points.each_cons(2).map { |earlier, later| later.first - earlier.first }.uniq, "points must be one step apart"
  end

  def test_prometheus_label_values
    envelope = prometheus.label_values("job")

    assert_includes envelope["data"], "prometheus"
  end

  def test_prometheus_rejects_bad_promql_with_its_own_message
    error = assert_raises(Toolkit::QueryRejected) { prometheus.query(expression: "rate(") }

    assert_includes error.message, "parse error"
  end

  def test_tempo_search_returns_a_traces_list
    result = tempo.search(query: "{}", window: last_hours(6), limit: 5)

    assert_kind_of Array, result["traces"]
    assert_operator result["traces"].size, :<=, 5
  end

  def test_tempo_returns_a_whole_trace_for_an_id_it_found
    found = tempo.search(query: "{}", window: last_hours(6), limit: 1)["traces"].first
    skip "no traces in the last 6 hours; generate some with bin/traffic in the example app" unless found

    trace = tempo.trace(found["traceID"], window: last_hours(6))

    assert_kind_of Array, trace["batches"]
    refute_empty trace["batches"]
  end

  def test_tempo_rejects_bad_traceql_with_the_parser_message
    error = assert_raises(Toolkit::QueryRejected) { tempo.search(query: "{ nope", window: last_hours(1)) }

    assert_includes error.message.downcase, "parse"
  end

  def test_tempo_raises_not_found_for_an_unknown_trace
    assert_raises(Transport::NotFound) { tempo.trace("0" * 32) }
  end

  def test_tempo_lists_attribute_names
    refute_empty tempo.tags(window: last_hours(6)).values.flatten
  end

  def test_every_call_is_in_the_audit_log_with_status_and_duration
    prometheus.query(expression: "up")
    tempo.tags(window: last_hours(1))

    entries = audit_entries(@audit)
    assert_equal [ "prometheus", "tempo" ], entries.map { |entry| entry["backend"] }
    assert(entries.all? { |entry| entry["status"] == 200 && entry["duration_ms"].positive? })
  end
end
