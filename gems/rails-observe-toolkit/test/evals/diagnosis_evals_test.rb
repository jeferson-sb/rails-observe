require "test_helper"
require "rails_observe/evals"

class DiagnosisEvalsTest < Minitest::Test
  Evals = RailsObserve::Evals
  Investigation = RailsObserve::Toolkit::Investigation
  Expectations = Evals::DiagnosisExpectations

  # Wording taken from real findings of the analyzers, so the catalog patterns are checked against what they match in practice.
  COUPON = %(NoMethodError "undefined method 'percent_off' for nil" raised in PlaceOrder#discount_percent (app/services/place_order.rb:43), in 10 of 10 failed request(s) examined, release v2.).freeze
  ERRORS = "POST /orders error rate rose from 0.0% on eval-r-baseline to 27.5% on eval-r-coupon_crash.".freeze
  N_PLUS_ONE = %(Across 5 traces of GET /orders, `SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = ?` ran 30 times per request, taking 45 ms in total.).freeze
  SLOW_QUERY = "Across 5 traces of GET /products (150 ms each on average), 84% of the time (126 ms per request) is spent in SELECT products itself, in 1 call(s) per request, not in anything it calls.".freeze
  SLOW_CHECKOUT = "Across 5 traces of POST /orders (420 ms each on average), 80% of the time (336 ms per request) is spent in tax_calculator itself, in 1 call(s) per request, not in anything it calls.".freeze
  HEALTHY = "GET /products is #3 slowest: typical p95 32 ms (worst 164 ms), 1.5 requests/s, 0.0% errors.".freeze

  def entry(id, claim)
    Investigation::Entry.new(id: id, kind: "finding", source: "test", claim: claim, data: {}, evidence: [])
  end

  def hypothesis(title: "A cause", confidence: "high", supporting: [ "F1" ], guess: false)
    Investigation::Hypothesis.new(title: title, explanation: "why", confidence: confidence, supporting: supporting, contradicting: [], what_would_confirm: "", suggested_actions: [], guess: guess)
  end

  def diagnosis(hypotheses: [ hypothesis ], evidence: [ entry("F1", COUPON) ], incident_id: nil, recalled: [])
    Investigation::Diagnosis.new(question: "q", service: "shop", summary: "s", hypotheses: hypotheses, evidence: evidence, queries: [], limits: [], recalled: recalled,
      usage: Investigation::Usage.none, incident_id: incident_id)
  end

  def judge(expectation, diagnosis, repeat: nil)
    expectation.call(Evals::DiagnosisOutcome.new(diagnosis: diagnosis, repeat: repeat), scenario: "coupon_crash")
  end

  def lead_cites(pattern = /NoMethodError.*discount_percent/)
    Expectations::LeadCites.new(pattern: pattern, names: "the crash")
  end

  # ---- LeadCites

  def test_the_leading_hypothesis_passes_when_it_cites_the_finding_of_the_fault
    result = judge(lead_cites, diagnosis)

    assert result.pass?, result.detail
    assert_includes result.detail, "F1"
  end

  def test_it_fails_when_the_leading_hypothesis_cites_other_evidence
    result = judge(lead_cites, diagnosis(evidence: [ entry("F1", HEALTHY) ]))

    assert result.fail?
    assert_includes result.detail, "none of which shows the crash"
  end

  def test_it_fails_when_the_only_hypotheses_are_guesses
    result = judge(lead_cites, diagnosis(hypotheses: [ hypothesis(supporting: [], guess: true, confidence: "low") ]))

    assert result.fail?
    assert_includes result.detail, "no hypothesis cites any evidence"
  end

  def test_it_fails_when_there_is_no_hypothesis_at_all
    assert judge(lead_cites, diagnosis(hypotheses: [])).fail?
  end

  def test_the_right_evidence_with_only_low_confidence_still_fails
    result = judge(lead_cites, diagnosis(hypotheses: [ hypothesis(confidence: "low") ]))

    assert result.fail?
    assert_includes result.detail, "only low confidence"
  end

  def test_a_lower_ranked_hypothesis_does_not_rescue_a_wrong_leading_one
    wrong_then_right = [ hypothesis(title: "wrong", supporting: [ "F2" ]), hypothesis(title: "right", supporting: [ "F1" ]) ]

    result = judge(lead_cites, diagnosis(hypotheses: wrong_then_right, evidence: [ entry("F1", COUPON), entry("F2", HEALTHY) ]))

    assert result.fail?
  end

  def test_the_result_keeps_the_hypotheses_and_what_they_cited_so_a_failure_can_be_read
    result = judge(lead_cites, diagnosis(hypotheses: [ hypothesis(title: "Cache", supporting: [ "F2" ]) ], evidence: [ entry("F2", HEALTHY) ]))

    assert_equal [ "[high] Cache (cites F2)" ], result.claims
  end

  # ---- NothingConfident

  def test_a_healthy_release_with_no_hypothesis_passes
    assert judge(Expectations::NothingConfident.new, diagnosis(hypotheses: [], evidence: [ entry("F1", HEALTHY) ])).pass?
  end

  def test_a_low_confidence_hunch_about_a_healthy_release_is_tolerated
    assert judge(Expectations::NothingConfident.new, diagnosis(hypotheses: [ hypothesis(confidence: "low") ])).pass?
  end

  def test_blaming_a_healthy_release_with_medium_or_high_confidence_fails
    %w[medium high].each do |confidence|
      result = judge(Expectations::NothingConfident.new, diagnosis(hypotheses: [ hypothesis(confidence: confidence) ]))

      assert result.fail?, confidence
      assert_includes result.detail, "blamed a healthy release"
    end
  end

  def test_a_guess_does_not_count_as_blaming
    assert judge(Expectations::NothingConfident.new, diagnosis(hypotheses: [ hypothesis(supporting: [], guess: true, confidence: "low") ])).pass?
  end

  def test_with_no_evidence_gathered_a_healthy_verdict_means_nothing
    assert judge(Expectations::NothingConfident.new, diagnosis(hypotheses: [], evidence: [])).inconclusive?
  end

  # ---- RecallsEarlier

  def recalled(id, status: "confirmed")
    { id: id, status: status, reason: "same signature as this investigation" }
  end

  def test_a_repeat_that_recalls_the_confirmed_incident_passes
    result = judge(Expectations::RecallsEarlier.new, diagnosis(incident_id: 4), repeat: diagnosis(recalled: [ recalled(4) ]))

    assert result.pass?, result.detail
  end

  def test_a_repeat_that_does_not_recall_it_fails
    result = judge(Expectations::RecallsEarlier.new, diagnosis(incident_id: 4), repeat: diagnosis(recalled: [ recalled(9) ]))

    assert result.fail?
    assert_includes result.detail, "did not recall incident 4"
  end

  def test_recalling_it_as_something_other_than_confirmed_fails
    result = judge(Expectations::RecallsEarlier.new, diagnosis(incident_id: 4), repeat: diagnosis(recalled: [ recalled(4, status: "proposed") ]))

    assert result.fail?
  end

  def test_without_a_first_incident_or_a_repeat_there_is_no_verdict
    assert judge(Expectations::RecallsEarlier.new, diagnosis(incident_id: nil)).inconclusive?
    assert judge(Expectations::RecallsEarlier.new, diagnosis(incident_id: 4), repeat: nil).inconclusive?
  end

  # ---- the catalog's patterns against real wording

  def pattern_for(scenario)
    Evals::DiagnosisCatalog.expectations_for(scenario).first.instance_variable_get(:@pattern)
  end

  def test_each_pattern_matches_the_findings_of_its_fault_and_not_the_others
    matching = { "coupon_crash" => [ COUPON, ERRORS ], "n_plus_one" => [ N_PLUS_ONE ], "slow_query" => [ SLOW_QUERY ], "slow_checkout" => [ SLOW_CHECKOUT ] }
    everything = [ COUPON, ERRORS, N_PLUS_ONE, SLOW_QUERY, SLOW_CHECKOUT, HEALTHY ]

    matching.each do |scenario, claims|
      claims.each { |claim| assert_match pattern_for(scenario), claim, "#{scenario} should match #{claim[0, 40]}" }
      (everything - claims).each { |claim| refute_match pattern_for(scenario), claim, "#{scenario} should not match #{claim[0, 40]}" }
    end
  end

  def test_a_latency_regression_finding_is_accepted_for_the_endpoint_of_the_fault_only
    assert_match pattern_for("slow_query"), "GET /products p95 latency rose from 31 ms on a to 123 ms on b (4.0x)"
    refute_match pattern_for("slow_query"), "GET /orders p95 latency rose from 31 ms on a to 123 ms on b (4.0x)"
    assert_match pattern_for("n_plus_one"), "GET /orders p95 latency rose from 78 ms on a to 502 ms on b (6.4x)"
  end

  def test_every_scenario_of_the_analyzer_catalog_has_diagnosis_expectations_too
    assert_equal Evals::Catalog::SCENARIOS.keys.sort, Evals::DiagnosisCatalog::SCENARIOS.keys.sort
  end

  # ---- the runner

  def manifest
    entries = %w[baseline control n_plus_one slow_query slow_checkout coupon_crash].map do |name|
      { "name" => name, "release" => "rel-#{name}", "faults" => [], "started_at" => "2026-12-10T12:00:00Z", "ended_at" => "2026-12-10T12:01:00Z" }
    end
    Evals::Manifest.parse(JSON.generate({ "run_id" => "r", "service" => "shop", "baseline" => "baseline", "scenarios" => entries }))
  end

  def now
    Time.utc(2026, 12, 10, 12, 30)
  end

  def runner(investigate:, confirm: ->(_id) { })
    Evals::DiagnosisRunner.new(manifest: manifest, investigate: investigate, confirm: confirm, now: now, sleeper: ->(_seconds) { })
  end

  def scripted(by_release)
    ->(question:, window:, service:) { by_release.fetch(question[/rel-\w+/]).then { |value| value.respond_to?(:call) ? value.call : value } }
  end

  def good_answers
    {
      "rel-control" => diagnosis(hypotheses: [], evidence: [ entry("F1", HEALTHY) ]),
      "rel-n_plus_one" => diagnosis(evidence: [ entry("F1", N_PLUS_ONE) ]),
      "rel-slow_query" => diagnosis(evidence: [ entry("F1", SLOW_QUERY) ]),
      "rel-slow_checkout" => diagnosis(evidence: [ entry("F1", SLOW_CHECKOUT) ]),
      "rel-coupon_crash" => diagnosis(incident_id: 3, recalled: [ recalled(3) ])
    }
  end

  def test_scores_every_scenario_except_the_baseline
    results = runner(investigate: scripted(good_answers)).call

    assert_equal %w[control n_plus_one slow_query slow_checkout coupon_crash], results.map(&:scenario).uniq
    assert results.all?(&:pass?), results.reject(&:pass?).map(&:detail).inspect
    assert_equal 6, results.size
  end

  def test_the_question_names_the_two_releases_and_never_the_fault
    questions = []
    investigate = ->(question:, window:, service:) { questions << question; good_answers.fetch(question[/rel-\w+/]) }

    runner(investigate: investigate).call

    assert_includes questions.first, "rel-control was deployed after rel-baseline"
    stripped = questions.map { |question| question.gsub(/rel-\w+/, "REL") }
    assert_equal 1, stripped.uniq.size, "the question must not differ by scenario beyond the release names"
    refute_match(/coupon|n_plus_one|slow_query|slow_checkout|N\+1|crash|tax/i, stripped.first)
  end

  def test_the_repeat_runs_only_where_asked_and_confirms_the_first_incident
    calls = Hash.new(0)
    confirmed = []
    investigate = ->(question:, window:, service:) { release = question[/rel-\w+/]; calls[release] += 1; good_answers.fetch(release) }

    runner(investigate: investigate, confirm: ->(id) { confirmed << id }).call

    assert_equal 2, calls["rel-coupon_crash"]
    assert_equal 1, calls["rel-n_plus_one"]
    assert_equal [ 3 ], confirmed
  end

  def test_a_provider_failure_is_inconclusive_for_that_scenario_and_the_others_still_run
    answers = good_answers.merge("rel-slow_query" => -> { raise Investigation::ProviderError, "RateLimitError: quota" })

    results = runner(investigate: scripted(answers)).call

    slow_query = results.select { |result| result.scenario == "slow_query" }
    assert slow_query.all?(&:inconclusive?)
    assert_includes slow_query.first.detail, "quota"
    assert results.reject { |result| result.scenario == "slow_query" }.all?(&:pass?)
  end

  def test_an_unusable_answer_from_the_model_is_a_failure
    answers = good_answers.merge("rel-slow_checkout" => -> { raise Investigation::InvalidAnswer, "the model's answer was not valid JSON" })

    result = runner(investigate: scripted(answers)).call.find { |item| item.scenario == "slow_checkout" }

    assert result.fail?
    assert_includes result.detail, "not valid JSON"
  end

  def test_a_backend_failure_is_inconclusive
    answers = good_answers.merge("rel-control" => -> { raise RailsObserve::Toolkit::Transport::ConnectionFailed, "could not reach tempo" })

    result = runner(investigate: scripted(answers)).call.find { |item| item.scenario == "control" }

    assert result.inconclusive?
  end

  def busy(message = "ServiceUnavailableError: This model is currently experiencing high demand")
    -> { raise Investigation::ProviderError, message }
  end

  def test_a_busy_provider_is_waited_out_and_tried_again
    attempts = 0
    waited = []
    flaky = ->(question:, window:, service:) do
      release = question[/rel-\w+/]
      next good_answers.fetch(release) unless release == "rel-slow_query"
      (attempts += 1) < 3 ? raise(Investigation::ProviderError, "RateLimitError: slow down") : good_answers.fetch(release)
    end

    results = Evals::DiagnosisRunner.new(manifest: manifest, investigate: flaky, confirm: ->(_id) { }, now: now, sleeper: ->(seconds) { waited << seconds }).call

    assert results.all?(&:pass?), results.reject(&:pass?).map(&:detail).inspect
    assert_equal [ 30, 60 ], waited
    assert_equal 3, attempts
  end

  def test_a_provider_that_keeps_refusing_ends_inconclusive_after_the_waits
    waited = []
    always = ->(question:, window:, service:) { raise Investigation::ProviderError, "RateLimitError: quota exceeded" }

    results = Evals::DiagnosisRunner.new(manifest: manifest, investigate: always, confirm: ->(_id) { }, now: now, only: [ "control" ], sleeper: ->(seconds) { waited << seconds }).call

    assert results.all?(&:inconclusive?)
    assert_equal [ 30, 60 ], waited
  end

  def test_an_error_that_is_not_about_load_is_not_retried
    waited = []
    bad_key = ->(question:, window:, service:) { raise Investigation::ProviderError, "UnauthorizedError: API key not valid" }

    results = Evals::DiagnosisRunner.new(manifest: manifest, investigate: bad_key, confirm: ->(_id) { }, now: now, only: [ "control" ], sleeper: ->(seconds) { waited << seconds }).call

    assert results.all?(&:inconclusive?)
    assert_empty waited
  end

  def test_only_the_named_scenarios_run
    asked = []
    investigate = ->(question:, window:, service:) { asked << question[/rel-\w+/]; good_answers.fetch(question[/rel-\w+/]) }

    results = Evals::DiagnosisRunner.new(manifest: manifest, investigate: investigate, confirm: ->(_id) { }, now: now, only: [ "control", "slow_query" ]).call

    assert_equal %w[rel-control rel-slow_query], asked
    assert_equal %w[control slow_query], results.map(&:scenario).uniq
  end

  def test_the_scorecard_exit_code_follows_the_results
    failing = good_answers.merge("rel-n_plus_one" => diagnosis(evidence: [ entry("F1", HEALTHY) ]))

    assert_equal 0, Evals::Scorecard.new(runner(investigate: scripted(good_answers)).call).exit_code
    assert_equal 1, Evals::Scorecard.new(runner(investigate: scripted(failing)).call).exit_code
  end
end
