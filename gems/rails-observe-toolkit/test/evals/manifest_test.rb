require "test_helper"
require "rails_observe/evals"

class EvalsManifestTest < Minitest::Test
  Manifest = RailsObserve::Evals::Manifest
  Invalid = RailsObserve::Evals::InvalidManifest

  def manifest_json(**overrides)
    JSON.generate({
      "run_id" => "20261210T230000Z", "service" => "ecommerce", "baseline" => "baseline",
      "scenarios" => [
        { "name" => "baseline", "release" => "eval-1-baseline", "faults" => [], "started_at" => "2026-12-10T23:00:00Z", "ended_at" => "2026-12-10T23:01:15Z" },
        { "name" => "slow_query", "release" => "eval-1-slow_query", "faults" => [ "slow_query" ], "started_at" => "2026-12-10T23:03:00Z", "ended_at" => "2026-12-10T23:04:15Z" }
      ]
    }.merge(overrides))
  end

  def test_parses_a_run
    manifest = Manifest.parse(manifest_json)

    assert_equal [ "20261210T230000Z", "ecommerce", "baseline" ], [ manifest.run_id, manifest.service, manifest.baseline ]
    assert_equal [ "eval-1-baseline", "eval-1-slow_query" ], manifest.scenarios.map(&:release)
    assert_equal [ "slow_query" ], manifest.scenarios.last.faults
    assert_equal Time.utc(2026, 12, 10, 23, 3), manifest.scenarios.last.started_at
  end

  def test_candidates_are_every_scenario_except_the_baseline
    manifest = Manifest.parse(manifest_json)

    assert_equal [ "slow_query" ], manifest.candidates.map(&:name)
    assert_equal "eval-1-baseline", manifest.baseline_run.release
  end

  def test_the_window_starts_shortly_before_the_first_release_and_ends_now
    manifest = Manifest.parse(manifest_json)
    now = Time.utc(2026, 12, 10, 23, 10)

    window = manifest.window(now: now)

    assert_equal [ Time.utc(2026, 12, 10, 22, 58), now ], [ window.from, window.to ]
  end

  def test_a_run_older_than_the_window_limit_is_refused_with_a_clear_message
    manifest = Manifest.parse(manifest_json)

    error = assert_raises(Invalid) { manifest.window(now: Time.utc(2026, 12, 11, 6, 0)) }

    assert_includes error.message, "hours old"
    assert_includes error.message, "run it again"
  end

  def test_rejects_unreadable_manifests
    [ "not json", "{}", manifest_json("scenarios" => [ { "name" => "x" } ]), manifest_json("baseline" => "missing") ].each do |bad|
      assert_raises(Invalid, "expected #{bad[0, 40].inspect} to be refused") { Manifest.parse(bad) }
    end
  end

  def test_rejects_a_bad_timestamp
    bad = JSON.parse(manifest_json).tap { |data| data["scenarios"][0]["started_at"] = "yesterday" }

    assert_raises(Invalid) { Manifest.parse(JSON.generate(bad)) }
  end

  def test_load_reports_a_missing_file
    error = assert_raises(Invalid) { Manifest.load("/nonexistent/manifest.json") }

    assert_includes error.message, "no manifest"
  end

  def test_load_reads_a_file
    path = File.join(Dir.mktmpdir, "manifest.json")
    File.write(path, manifest_json)

    assert_equal "ecommerce", Manifest.load(path).service
  end
end
