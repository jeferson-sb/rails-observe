require "test_helper"

class InvestigationVerifierTest < Minitest::Test
  Investigation = RailsObserve::Toolkit::Investigation
  Verifier = Investigation::Verifier

  def ledger
    ledger = Investigation::Ledger.new
    finding = { analyzer: "a", kind: "slow_endpoint", claim: "POST /orders is slow", data: {}, evidence: [] }
    ledger.add_result("slowest_endpoints", { findings: [ finding, finding.merge(claim: "GET /x is fine") ], limits: [ "few samples" ] })
    ledger
  end

  def hypothesis(**overrides)
    { "title" => "N+1", "explanation" => "queries repeat", "confidence" => "medium", "supporting" => [ "F1" ], "contradicting" => [], "what_would_confirm" => "check the SQL", "suggested_actions" => [ "add includes" ] }.merge(overrides)
  end

  def verify(answer, ledger: self.ledger)
    text = answer.is_a?(String) ? answer : JSON.generate(answer)
    Verifier.call(text, ledger: ledger, question: "why?", service: "shop", usage: Investigation::Usage.new(input_tokens: 1, output_tokens: 2))
  end

  def answer(*hypotheses, **extra)
    { "summary" => "Probably N+1.", "hypotheses" => hypotheses, "could_not_check" => [ "no logs" ] }.merge(extra.transform_keys(&:to_s))
  end

  def test_a_hypothesis_that_cites_real_evidence_is_kept_as_it_was_given
    diagnosis = verify(answer(hypothesis))

    only_hypothesis = only(diagnosis.hypotheses)
    assert_equal [ "N+1", "medium", [ "F1" ], false ], [ only_hypothesis.title, only_hypothesis.confidence, only_hypothesis.supporting, only_hypothesis.guess ]
    assert_equal [ "add includes" ], only_hypothesis.suggested_actions
    assert_equal "Probably N+1.", diagnosis.summary
  end

  def test_citations_that_are_not_in_the_evidence_are_removed_and_reported
    diagnosis = verify(answer(hypothesis("supporting" => [ "F1", "F9" ], "contradicting" => [ "F2", "X1" ])))

    kept = only(diagnosis.hypotheses)
    assert_equal [ "F1" ], kept.supporting
    assert_equal [ "F2" ], kept.contradicting
    assert(diagnosis.limits.any? { |note| note.include?("F9") && note.include?("X1") })
  end

  def test_a_hypothesis_with_no_real_citation_is_a_guess_capped_at_low
    diagnosis = verify(answer(hypothesis("confidence" => "high", "supporting" => [ "F7" ])))

    guess = only(diagnosis.hypotheses)
    assert guess.guess
    assert_equal "low", guess.confidence
    assert_empty guess.supporting
    assert(diagnosis.limits.any? { |note| note.include?("guess") })
  end

  def test_high_confidence_needs_two_pieces_of_evidence
    one = verify(answer(hypothesis("confidence" => "high", "supporting" => [ "F1" ]))).hypotheses.first
    two = verify(answer(hypothesis("confidence" => "high", "supporting" => [ "F1", "F2" ]))).hypotheses.first

    assert_equal "medium", one.confidence
    assert_equal "high", two.confidence
  end

  def test_repeated_ids_count_once
    kept = verify(answer(hypothesis("confidence" => "high", "supporting" => [ "F1", "F1" ]))).hypotheses.first

    assert_equal [ "F1" ], kept.supporting
    assert_equal "medium", kept.confidence
  end

  def test_an_unknown_confidence_becomes_low
    assert_equal "low", verify(answer(hypothesis("confidence" => "certain"))).hypotheses.first.confidence
  end

  def test_guesses_are_listed_after_supported_hypotheses_whatever_their_order
    diagnosis = verify(answer(hypothesis("title" => "wild guess", "supporting" => []), hypothesis("title" => "supported")))

    assert_equal [ "supported", "wild guess" ], diagnosis.hypotheses.map(&:title)
  end

  def test_only_a_few_hypotheses_are_kept_and_the_rest_are_reported
    many = Array.new(8) { |index| hypothesis("title" => "h#{index}") }

    diagnosis = verify(answer(*many))

    assert_equal 5, diagnosis.hypotheses.size
    assert(diagnosis.limits.any? { |note| note.include?("3 more hypothesis") })
  end

  def test_malformed_hypotheses_are_skipped
    diagnosis = verify(answer("just a string", { "no_title" => true }, hypothesis))

    assert_equal [ "N+1" ], diagnosis.hypotheses.map(&:title)
  end

  def test_the_limits_combine_what_the_tools_reported_what_the_model_could_not_check_and_what_the_checks_changed
    diagnosis = verify(answer(hypothesis("supporting" => [ "F1", "F9" ])))

    assert_includes diagnosis.limits, "few samples"
    assert_includes diagnosis.limits, "no logs"
    assert(diagnosis.limits.any? { |note| note.include?("F9") })
  end

  def test_the_diagnosis_carries_the_evidence_and_the_queries
    diagnosis = verify(answer(hypothesis))

    assert_equal %w[F1 F2], diagnosis.evidence.map(&:id)
    assert_equal "shop", diagnosis.service
    assert_equal 3, diagnosis.usage.total
  end

  def test_an_answer_in_a_code_fence_is_accepted
    diagnosis = verify("```json\n#{JSON.generate(answer(hypothesis))}\n```")

    assert_equal 1, diagnosis.hypotheses.size
  end

  def test_an_answer_that_is_not_json_or_not_an_object_is_refused
    [ "I think it is the database.", "", "[1, 2]", "null" ].each do |text|
      assert_raises(Investigation::InvalidAnswer, "expected #{text.inspect} to be refused") { verify(text) }
    end
  end

  def test_very_long_text_is_cut
    diagnosis = verify(answer(hypothesis("explanation" => "x" * 10_000)))

    assert_equal 1_500, diagnosis.hypotheses.first.explanation.length
  end

  def test_the_schema_asks_for_what_the_verifier_reads
    properties = Verifier::SCHEMA.dig("properties", "hypotheses", "items", "properties").keys

    assert_equal %w[title explanation confidence supporting contradicting what_would_confirm suggested_actions], properties
  end

  def test_redacting_a_diagnosis_cleans_the_models_words_but_not_the_evidence_ids
    policy = RailsObserve::Toolkit::Redaction::Policy.new
    diagnosis = verify(answer(hypothesis("explanation" => "ana@example.com hit it, token=abc", "suggested_actions" => [ "email ana@example.com" ])), ledger: ledger)

    redacted = diagnosis.redact(policy)

    kept = redacted.hypotheses.first
    assert_equal "[email] hit it, token=[redacted]", kept.explanation
    assert_equal [ "email [email]" ], kept.suggested_actions
    assert_equal [ "F1" ], kept.supporting
  end
end
