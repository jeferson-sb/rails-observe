require "test_helper"
require "rails_observe/evals"

class LogExpectationsTest < Minitest::Test
  Evals = RailsObserve::Evals
  E = Evals::Expectations

  FRAME = { "kind" => "app", "path" => "app/services/place_order.rb", "line" => 43, "label" => "PlaceOrder#discount_percent", "package" => nil }.freeze

  def crash(exception_class: "NoMethodError", frame: FRAME)
    log_event("exception.reported", trace_id: "a" * 32, payload: { "exception_class" => exception_class, "message" => "boom", "fingerprint" => "fp1", "top_frame" => frame, "frames" => [ frame ] })
  end

  def with_source
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "app/services"))
      File.write(File.join(dir, "app/services/place_order.rb"), (1..60).map { |number| number == 43 ? "      coupon.percent_off" : "      # line #{number}" }.join("\n") + "\n")
      yield Toolkit::Source::Checkout.new(root: dir)
    end
  end

  def context(logs:, source: nil)
    Evals::Context.new(metrics: FakeAdapters::Metrics.new, traces: FakeAdapters::Traces.new, logs: logs, window: window, service: "shop", baseline: "base", release: "rel", source: source)
  end

  def explains
    E::ExplainsExceptionFromLogs.new(exception_class: "NoMethodError", path: "app/services/place_order.rb", label: "discount_percent", code_includes: "percent_off")
  end

  # ---- ExplainsExceptionFromLogs

  def test_passes_when_the_crash_is_explained_from_the_logs_with_the_failing_line
    with_source do |source|
      result = explains.call(context(logs: FakeAdapters::Logs.new(events: [ crash ]), source: source), scenario: "coupon_crash")

      assert result.pass?, result.detail
    end
  end

  def test_fails_when_another_exception_is_the_top_one
    with_source do |source|
      result = explains.call(context(logs: FakeAdapters::Logs.new(events: [ crash(exception_class: "Timeout::Error") ]), source: source), scenario: "coupon_crash")

      assert result.fail?
      assert_includes result.detail, "Timeout::Error"
    end
  end

  def test_fails_when_it_is_located_in_the_wrong_place
    elsewhere = FRAME.merge("path" => "app/models/other.rb", "label" => "Other#x")
    with_source do |source|
      result = explains.call(context(logs: FakeAdapters::Logs.new(events: [ crash(frame: elsewhere) ]), source: source), scenario: "coupon_crash")

      assert result.fail?
    end
  end

  def test_fails_when_no_event_was_reported
    result = explains.call(context(logs: FakeAdapters::Logs.new(events: [])), scenario: "coupon_crash")

    assert_includes [ :fail, :inconclusive ], result.status
    refute result.pass?
  end

  def test_fails_when_the_checkout_cannot_show_the_failing_line
    result = explains.call(context(logs: FakeAdapters::Logs.new(events: [ crash ]), source: nil), scenario: "coupon_crash")

    assert result.fail?
    assert_includes result.detail, "no source code"
  end

  def test_is_inconclusive_without_a_logs_backend_never_a_pass
    result = explains.call(context(logs: nil), scenario: "coupon_crash")

    assert result.inconclusive?
    assert_includes result.detail, "LOKI_URL"
  end

  # ---- NoExceptionEvents

  def test_a_healthy_release_with_no_exception_events_passes
    assert E::NoExceptionEvents.new.call(context(logs: FakeAdapters::Logs.new(events: [])), scenario: "control").pass?
  end

  def test_a_healthy_release_that_reports_an_exception_fails
    result = E::NoExceptionEvents.new.call(context(logs: FakeAdapters::Logs.new(events: [ crash ])), scenario: "control")

    assert result.fail?
    assert_includes result.detail, "healthy release"
  end

  def test_no_exception_events_check_is_inconclusive_without_a_logs_backend
    assert E::NoExceptionEvents.new.call(context(logs: nil), scenario: "control").inconclusive?
  end

  # ---- the catalog and the runner

  def test_the_catalog_checks_the_crash_and_the_control_in_the_logs
    assert(Evals::Catalog.expectations_for("coupon_crash").any? { |expectation| expectation.is_a?(E::ExplainsExceptionFromLogs) })
    assert(Evals::Catalog.expectations_for("control").any? { |expectation| expectation.is_a?(E::NoExceptionEvents) })
  end

  def test_the_runner_passes_the_logs_backend_to_the_checks
    manifest = Evals::Manifest.parse(JSON.generate({
      "run_id" => "r", "service" => "shop", "baseline" => "baseline",
      "scenarios" => %w[baseline control].map { |name| { "name" => name, "release" => name, "faults" => [], "started_at" => "2026-12-10T12:00:00Z", "ended_at" => "2026-12-10T12:01:00Z" } }
    }))
    runner = ->(logs) { Evals::Runner.new(manifest: manifest, metrics: FakeAdapters::Metrics.new(deploys: [ deploy("baseline", minutes_in: 0), deploy("control", minutes_in: 30) ]), traces: FakeAdapters::Traces.new, logs: logs, now: Time.utc(2026, 12, 10, 12, 30)).call }

    with_logs = runner.call(FakeAdapters::Logs.new(events: [])).find { |result| result.check == "explain (logs): no exceptions reported" }
    without = runner.call(nil).find { |result| result.check == "explain (logs): no exceptions reported" }

    assert with_logs.pass?, with_logs.detail
    assert without.inconclusive?
  end
end
