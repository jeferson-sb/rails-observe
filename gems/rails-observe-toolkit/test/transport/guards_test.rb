require "test_helper"

class CallBudgetTest < Minitest::Test
  def test_allows_calls_up_to_the_maximum_then_raises
    budget = Transport::CallBudget.new(max_calls: 2)

    budget.consume!("tempo")
    budget.consume!("prometheus")
    error = assert_raises(Transport::BudgetExceeded) { budget.consume!("tempo") }

    assert_equal 2, budget.used
    assert_equal 0, budget.remaining
    assert_includes error.message, "2"
    assert_includes error.message, "tempo"
  end

  def test_unlimited_never_raises_and_reports_no_remaining_count
    budget = Transport::CallBudget.unlimited

    100.times { budget.consume!("tempo") }

    assert_equal 100, budget.used
    assert_nil budget.remaining
  end

  def test_is_safe_to_share_between_threads
    budget = Transport::CallBudget.new(max_calls: 50)

    threads = Array.new(10) { Thread.new { 5.times { budget.consume!("tempo") } } }
    threads.each(&:join)

    assert_equal 50, budget.used
    assert_raises(Transport::BudgetExceeded) { budget.consume!("tempo") }
  end
end

class AuditLogTest < Minitest::Test
  def test_writes_one_json_line_per_record_with_a_timestamp
    io = StringIO.new
    log = Transport::AuditLog.new(io)

    log.record(backend: "tempo", path: "/api/search", status: 200)
    log.record(backend: "prometheus", path: "/api/v1/query", status: 200)

    first, second = io.string.lines.map { |line| JSON.parse(line) }
    assert_equal [ "tempo", "/api/search" ], first.values_at("backend", "path")
    assert_equal "prometheus", second["backend"]
    assert_match(/\A\d{4}-\d\d-\d\dT[\d:.]+Z\z/, first["timestamp"])
  end

  def test_the_null_log_writes_nothing_and_does_not_fail
    assert_nil Transport::AuditLog.null.record(backend: "tempo")
  end

  def test_to_file_appends_and_flushes
    path = File.join(Dir.mktmpdir, "audit.jsonl")

    Transport::AuditLog.to_file(path).record(backend: "tempo")
    Transport::AuditLog.to_file(path).record(backend: "prometheus")

    assert_equal [ "tempo", "prometheus" ], File.readlines(path).map { |line| JSON.parse(line)["backend"] }
  end
end

class TimeWindowTest < Minitest::Test
  def test_last_builds_a_window_ending_now
    now = Time.utc(2026, 12, 10, 12, 0, 0)

    window = Transport::TimeWindow.last(3600, now: now)

    assert_equal [ Time.utc(2026, 12, 10, 11, 0, 0), now ], [ window.from, window.to ]
    assert_equal 3600, window.duration
    assert_equal [ now.to_i - 3600, now.to_i ], [ window.from_unix, window.to_unix ]
  end

  def test_rejects_a_window_that_does_not_start_before_it_ends
    now = Time.now

    assert_raises(Toolkit::InvalidQuery) { Transport::TimeWindow.new(from: now, to: now) }
    assert_raises(Toolkit::InvalidQuery) { Transport::TimeWindow.new(from: now, to: now - 1) }
  end

  def test_rejects_values_that_are_not_times
    assert_raises(Toolkit::InvalidQuery) { Transport::TimeWindow.new(from: "yesterday", to: Time.now) }
    assert_raises(Toolkit::InvalidQuery) { Transport::TimeWindow.new(from: 1, to: 2) }
  end
end

class ValidationTest < Minitest::Test
  def validation(**overrides)
    Transport::Validation.new(Transport::Limits.default.with(**overrides))
  end

  def test_query_must_be_a_non_empty_string_within_the_length_limit
    validation = validation(max_query_length: 10)

    assert_equal "up", validation.query!("up")
    assert_raises(Toolkit::InvalidQuery) { validation.query!("") }
    assert_raises(Toolkit::InvalidQuery) { validation.query!("   ") }
    assert_raises(Toolkit::InvalidQuery) { validation.query!(nil) }
    assert_raises(Toolkit::InvalidQuery) { validation.query!("x" * 11) }
  end

  def test_window_is_required_and_bounded
    validation = validation(max_window: 3600)
    ok = Transport::TimeWindow.last(3600)
    too_long = Transport::TimeWindow.last(3601)

    assert_equal ok, validation.window!(ok)
    assert_raises(Toolkit::InvalidQuery) { validation.window!(too_long) }
    assert_raises(Toolkit::InvalidQuery) { validation.window!(nil) }
  end

  def test_limit_is_an_integer_within_bounds
    validation = validation(max_results: 50)

    assert_equal 50, validation.limit!(50)
    [ 0, 51, -1, 2.5, "10", nil ].each { |bad| assert_raises(Toolkit::InvalidQuery, "expected #{bad.inspect} to be refused") { validation.limit!(bad) } }
  end

  def test_step_is_positive_and_keeps_points_within_the_limit
    validation = validation(max_points: 100)
    window = Transport::TimeWindow.last(1000)

    assert_equal 10, validation.step!(window, 10)
    assert_equal 10.5, validation.step!(window, 10.5)
    assert_raises(Toolkit::InvalidQuery) { validation.step!(window, 9) }
    assert_raises(Toolkit::InvalidQuery) { validation.step!(window, 0) }
    assert_raises(Toolkit::InvalidQuery) { validation.step!(window, -5) }
    assert_raises(Toolkit::InvalidQuery) { validation.step!(window, "10") }
  end
end
