require "test_helper"
require "rails_observe/evals"

class EvalsRunnerTest < Minitest::Test
  Evals = RailsObserve::Evals

  class UnreachableTraces < RailsObserve::Toolkit::Adapters::Base
    CAPABILITIES = %i[traces].freeze

    def search_traces(**)
      raise RailsObserve::Toolkit::Transport::ConnectionFailed, "could not reach tempo"
    end
  end

  def manifest(*scenarios)
    entries = scenarios.map do |name, release|
      { "name" => name, "release" => release, "faults" => [], "started_at" => "2026-12-10T12:00:00Z", "ended_at" => "2026-12-10T12:01:00Z" }
    end
    Evals::Manifest.parse(JSON.generate({ "run_id" => "r", "service" => "shop", "baseline" => "baseline", "scenarios" => entries }))
  end

  def now
    Time.utc(2026, 12, 10, 12, 30)
  end

  def flat_metrics(release)
    FakeAdapters::Metrics.new(
      deploys: [ deploy("base", minutes_in: 0), deploy(release, minutes_in: 30) ],
      latency: [ series(name: "latency_p95", labels: { "endpoint" => "GET /orders", "release" => "base" }, values: [ 25, 25, 25 ]), series(name: "latency_p95", labels: { "endpoint" => "GET /orders", "release" => release }, values: [ 25, 26, 24 ]) ]
    )
  end

  def test_scores_every_scenario_except_the_baseline_against_its_catalog_entry
    runner = Evals::Runner.new(manifest: manifest([ "baseline", "base" ], [ "control", "ctl" ]), metrics: flat_metrics("ctl"), traces: FakeAdapters::Traces.new, now: now)

    results = runner.call

    assert_equal [ "control" ], results.map(&:scenario).uniq
    comparison = results.find { |result| result.check.start_with?("deploy comparison") }
    assert comparison.pass?, comparison.detail
    assert results.find { |result| result.check.start_with?("repeated queries") }.inconclusive? # the fake has no traces
  end

  def test_a_scenario_the_catalog_does_not_know_is_inconclusive
    runner = Evals::Runner.new(manifest: manifest([ "baseline", "base" ], [ "mystery", "m" ]), metrics: flat_metrics("m"), traces: FakeAdapters::Traces.new, now: now)

    result = only(runner.call)

    assert result.inconclusive?
    assert_includes result.detail, "mystery"
  end

  def test_an_unreachable_backend_is_inconclusive_not_a_failure
    runner = Evals::Runner.new(manifest: manifest([ "baseline", "base" ], [ "control", "ctl" ]), metrics: flat_metrics("ctl"), traces: UnreachableTraces.new, now: now)

    results = runner.call

    unreachable = results.find { |result| result.check.start_with?("repeated queries") }
    assert unreachable.inconclusive?
    assert_includes unreachable.detail, "backend error: could not reach tempo"
    refute results.any?(&:fail?)
  end

  def test_a_run_that_is_too_old_is_refused_up_front
    assert_raises(Evals::InvalidManifest) do
      Evals::Runner.new(manifest: manifest([ "baseline", "base" ], [ "control", "ctl" ]), metrics: flat_metrics("ctl"), traces: FakeAdapters::Traces.new, now: now + (8 * 3600))
    end
  end
end

class EvalsScorecardTest < Minitest::Test
  Result = RailsObserve::Evals::Result
  Scorecard = RailsObserve::Evals::Scorecard

  def result(status, scenario: "control", check: "a check", detail: "ok", claims: [])
    Result.new(scenario: scenario, check: check, status: status, detail: detail, claims: claims)
  end

  def test_exit_code_is_zero_only_when_everything_passed
    assert_equal 0, Scorecard.new([ result(:pass), result(:pass) ]).exit_code
  end

  def test_a_failure_wins_over_everything_else
    assert_equal 1, Scorecard.new([ result(:pass), result(:inconclusive), result(:fail) ]).exit_code
  end

  def test_inconclusive_is_not_a_pass
    assert_equal 2, Scorecard.new([ result(:pass), result(:inconclusive) ]).exit_code
    assert_equal 2, Scorecard.new([]).exit_code
  end

  def test_the_summary_counts_each_outcome
    scorecard = Scorecard.new([ result(:pass), result(:pass), result(:fail), result(:inconclusive) ])

    assert_equal "2/4 passed, 1 failed, 1 inconclusive", scorecard.summary
  end

  def test_the_table_lists_every_check_and_explains_each_problem
    scorecard = Scorecard.new([
      result(:pass, scenario: "n_plus_one", check: "finds the loop"),
      result(:fail, scenario: "slow_query", check: "finds the slow query", detail: "missing: latency_regression GET /products", claims: [ "GET /orders p95 rose" ])
    ])

    text = scorecard.to_s

    assert_includes text, "PASS  n_plus_one  finds the loop"
    assert_includes text, "FAIL  slow_query  finds the slow query"
    assert_includes text, "1/2 passed, 1 failed, 0 inconclusive"
    assert_includes text, "fail: missing: latency_regression GET /products"
    assert_includes text, "- GET /orders p95 rose"
  end

  def test_a_clean_run_prints_no_details_section
    refute_includes Scorecard.new([ result(:pass) ]).to_s, "Details:"
  end

  def test_to_h_is_json_ready
    parsed = JSON.parse(JSON.generate(Scorecard.new([ result(:pass), result(:fail, detail: "boom") ]).to_h))

    assert_equal [ 1, "1/2 passed, 1 failed, 0 inconclusive" ], [ parsed["exit_code"], parsed["summary"] ]
    assert_equal [ "pass", "fail" ], parsed["results"].map { |entry| entry["status"] }
  end
end

class EvalsCatalogTest < Minitest::Test
  Catalog = RailsObserve::Evals::Catalog

  def test_covers_the_control_and_every_fault_the_example_app_can_inject
    assert_equal %w[control coupon_crash n_plus_one slow_checkout slow_query], Catalog::SCENARIOS.keys.sort
  end

  def test_every_scenario_checks_the_deploy_comparison_and_names_its_own_fault_exactly_once
    Catalog::SCENARIOS.each do |name, expectations|
      comparisons = expectations.grep(RailsObserve::Evals::Expectations::DeployComparison)

      assert_equal 1, comparisons.size, "#{name} needs exactly one deploy comparison"
      assert_operator expectations.size, :>=, 1
    end
  end

  def test_unknown_scenarios_have_no_expectations
    assert_nil Catalog.expectations_for("nonexistent")
  end
end
