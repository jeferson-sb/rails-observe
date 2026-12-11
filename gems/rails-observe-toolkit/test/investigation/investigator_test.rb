require "test_helper"
require "rails_observe/toolkit/mcp"

class InvestigatorTest < Minitest::Test
  Investigation = RailsObserve::Toolkit::Investigation
  Memory = RailsObserve::Toolkit::Memory
  StaticBackends = Struct.new(:metrics, :traces, :source)
  NOW = Time.utc(2026, 12, 10, 12, 0, 0)

  SETTINGS = <<~YAML.freeze
    service: shop
    llm:
      provider: gemini
      model: test-model
      api_key_env: GEMINI_API_KEY
      allowed_services: [shop]
      max_tool_calls: 5
      max_total_tokens: 1000
  YAML

  def config(yaml = SETTINGS)
    RailsObserve::Toolkit::Cli::Config.new(YAML.safe_load(yaml), env: { "GEMINI_API_KEY" => "k" })
  end

  def failing_trace
    stack = "/rails/app/services/place_order.rb:43:in 'PlaceOrder#discount_percent': boom (NoMethodError)\n\tfrom /rails/app/services/place_order.rb:20:in 'PlaceOrder#call'"
    root = span("a1", "POST /orders", from: 0, length: 10, kind: :server, status: :error, events: [ exception_event("NoMethodError", "undefined method 'percent_off' for nil", stack) ])
    trace(1, root)
  end

  def backends
    metrics = FakeAdapters::Metrics.new(latency: [ series(name: "latency_p95", labels: { "endpoint" => "POST /orders" }, values: [ 390, 400, 410 ]) ])
    StaticBackends.new(metrics, FakeAdapters::Traces.new(traces: [ failing_trace ]), nil)
  end

  def calls
    [ [ "slowest_endpoints", {} ], [ "explain_exceptions", {} ] ]
  end

  def answer(**overrides)
    {
      "summary" => "A NoMethodError on POST /orders.", "could_not_check" => [ "no logs" ],
      "hypotheses" => [ { "title" => "Unknown coupon crashes checkout", "explanation" => "percent_off is called on nil", "confidence" => "high", "supporting" => [ "F1", "F2" ],
                          "what_would_confirm" => "reproduce with an unknown coupon", "suggested_actions" => [ "guard the nil coupon" ] } ]
    }.merge(overrides)
  end

  def with_memory
    Dir.mktmpdir do |dir|
      store = Memory::Store.open(path: File.join(dir, "memory.sqlite3"), policy: RailsObserve::Toolkit::Redaction::Policy.new, now: -> { NOW })
      yield store
      store.close
    end
  end

  def investigator(llm, store: nil, yaml: SETTINGS, backends: self.backends)
    Investigation::Investigator.new(config: config(yaml), backends: backends, now: NOW, llm: llm, store: store)
  end

  def run_investigation(investigator, question: "why do orders fail?", service: "shop", endpoint: nil)
    investigator.call(question: question, window: window, service: service, endpoint: endpoint)
  end

  # ---- the happy path

  def test_explores_with_the_catalog_tools_then_concludes_from_the_evidence_alone
    llm = FakeLlm.new(calls: calls, answer: answer)

    diagnosis = run_investigation(investigator(llm))

    exploration = only(llm.explorations)
    assert_equal %w[list_releases slowest_endpoints compare_releases self_time_breakdown repeated_queries explain_exceptions], exploration[:tool_names]
    assert_equal [ 6, 5 ], [ exploration[:max_rounds], exploration[:max_tool_calls] ]
    prompt = only(llm.conclusions)[:prompt]
    assert_includes prompt, "[F1]"
    assert_includes prompt, "NoMethodError"
    assert_equal "Unknown coupon crashes checkout", only(diagnosis.hypotheses).title
    assert_equal "high", diagnosis.hypotheses.first.confidence
    assert_equal 500, diagnosis.usage.total
  end

  def test_the_conclusion_is_asked_for_without_tools_and_with_the_diagnosis_schema
    llm = FakeLlm.new(calls: calls, answer: answer)

    run_investigation(investigator(llm))

    conclusion = only(llm.conclusions)
    assert_equal Investigation::Verifier::SCHEMA, conclusion[:schema]
    assert_equal Investigation::Prompts::SYSTEM, conclusion[:system]
  end

  def test_the_diagnosis_lists_the_queries_run_and_the_evidence
    diagnosis = run_investigation(investigator(FakeLlm.new(calls: calls, answer: answer)))

    assert_equal %w[F1 F2], diagnosis.evidence.map(&:id)
    assert diagnosis.queries.any?
    assert_includes diagnosis.limits, "no logs"
  end

  def test_a_citation_the_model_invents_is_dropped_by_the_checks
    invented = answer("hypotheses" => [ answer["hypotheses"].first.merge("supporting" => [ "F1", "F42" ], "confidence" => "high") ])

    diagnosis = run_investigation(investigator(FakeLlm.new(calls: calls, answer: invented)))

    kept = only(diagnosis.hypotheses)
    assert_equal [ "F1" ], kept.supporting
    assert_equal "medium", kept.confidence
    assert(diagnosis.limits.any? { |note| note.include?("F42") })
  end

  def test_the_models_words_are_redacted_before_they_are_returned
    leaky = answer("summary" => "ana@example.com saw it", "hypotheses" => [ answer["hypotheses"].first.merge("explanation" => "token=abc123 is in the request") ])

    diagnosis = run_investigation(investigator(FakeLlm.new(calls: calls, answer: leaky)))

    assert_equal "[email] saw it", diagnosis.summary
    assert_equal "token=[redacted] is in the request", diagnosis.hypotheses.first.explanation
  end

  # ---- when it must not or cannot conclude

  def test_a_service_that_is_not_allowed_is_refused_before_anything_is_sent
    llm = FakeLlm.new(calls: calls, answer: answer)

    error = assert_raises(Toolkit::NotAllowed) { run_investigation(investigator(llm), service: "billing") }

    assert_includes error.message, "allowed_services"
    assert_empty llm.explorations
  end

  def test_without_llm_settings_nothing_runs
    llm = FakeLlm.new(answer: answer)

    error = assert_raises(Toolkit::NotAllowed) { run_investigation(investigator(llm, yaml: "service: shop\n")) }

    assert_includes error.message, "llm:"
    assert_empty llm.explorations
  end

  def test_when_no_findings_were_gathered_it_says_so_and_does_not_ask_the_model_to_conclude
    empty_backends = StaticBackends.new(FakeAdapters::Metrics.new, FakeAdapters::Traces.new, nil)
    llm = FakeLlm.new(calls: [ [ "slowest_endpoints", {} ] ], answer: answer)

    diagnosis = run_investigation(investigator(llm, backends: empty_backends))

    assert_empty diagnosis.hypotheses
    assert_equal Investigation::Investigator::INCONCLUSIVE, diagnosis.summary
    assert_empty llm.conclusions
  end

  def test_an_investigation_over_the_token_budget_stops_with_the_evidence_it_has
    llm = FakeLlm.new(calls: calls, answer: answer, explore_usage: [ 900, 200 ])

    diagnosis = run_investigation(investigator(llm))

    assert_empty diagnosis.hypotheses
    assert_includes diagnosis.summary, "over the budget of 1000"
    assert_equal %w[F1 F2], diagnosis.evidence.map(&:id)
    assert_empty llm.conclusions
  end

  def test_an_answer_that_is_not_json_fails_the_investigation_with_a_clear_error
    llm = FakeLlm.new(calls: calls, answer: "I think it is the database.")

    assert_raises(Investigation::InvalidAnswer) { run_investigation(investigator(llm)) }
  end

  def test_a_provider_failure_is_passed_on
    llm = FakeLlm.new(calls: calls, failure: Investigation::ProviderError.new("RateLimitError: slow down"))

    error = assert_raises(Investigation::ProviderError) { run_investigation(investigator(llm)) }

    assert_includes error.message, "slow down"
  end

  def test_a_tool_the_model_calls_with_bad_arguments_does_not_stop_the_investigation
    llm = FakeLlm.new(calls: [ [ "slowest_endpoints", { "query" => "up" } ], [ "slowest_endpoints", {} ] ], answer: answer("hypotheses" => []))

    diagnosis = run_investigation(investigator(llm))

    assert_includes JSON.parse(llm.tool_results.first)["error"], "unknown argument"
    assert_equal [ "F1" ], diagnosis.evidence.map(&:id)
  end

  # ---- memory

  def test_a_diagnosis_with_a_hypothesis_is_remembered_and_the_diagnosis_says_which_incident
    with_memory do |store|
      diagnosis = run_investigation(investigator(FakeLlm.new(calls: calls, answer: answer), store: store))

      incident = store.find(diagnosis.incident_id)
      assert_equal "proposed", incident.status
      assert_includes incident.summary, "Unknown coupon crashes checkout"
      assert_equal "POST /orders", incident.endpoint
      assert(incident.signatures.any? { |signature| signature.start_with?("exception:") })
    end
  end

  def test_an_inconclusive_investigation_is_not_remembered
    with_memory do |store|
      diagnosis = run_investigation(investigator(FakeLlm.new(calls: calls, answer: answer("hypotheses" => [])), store: store))

      assert_nil diagnosis.incident_id
      assert_empty store.recent
    end
  end

  def test_what_is_remembered_is_redacted
    with_memory do |store|
      leaky = answer("hypotheses" => [ answer["hypotheses"].first.merge("explanation" => "ana@example.com hit it") ])

      diagnosis = run_investigation(investigator(FakeLlm.new(calls: calls, answer: leaky), store: store))

      refute_includes JSON.generate(store.find(diagnosis.incident_id).to_h), "ana@example.com"
    end
  end

  def test_a_repeat_is_recognised_from_a_confirmed_earlier_incident_and_can_be_cited
    with_memory do |store|
      first = run_investigation(investigator(FakeLlm.new(calls: calls, answer: answer), store: store))
      store.give_feedback(first.incident_id, verdict: "confirmed", cause: "unknown coupon", resolution: "PR 12")
      cites_memory = ->(_prompt) { JSON.generate(answer("hypotheses" => [ answer["hypotheses"].first.merge("supporting" => [ "F2", "I#{first.incident_id}" ]) ])) }
      llm = FakeLlm.new(calls: calls, answer: cites_memory)

      second = run_investigation(investigator(llm, store: store))

      assert_equal [ first.incident_id ], second.recalled.map { |match| match[:id] }
      assert_equal "confirmed", second.recalled.first[:status]
      assert_includes only(llm.conclusions)[:prompt], "confirmed cause: unknown coupon"
      assert_equal [ "F2", "I#{first.incident_id}" ], second.hypotheses.first.supporting
    end
  end

  def test_incidents_known_before_exploring_are_shown_to_the_model_as_hints
    with_memory do |store|
      earlier = store.record(service: "shop", question: "q", summary: "orders were slow", diagnosis: {}, endpoint: "POST /orders", signatures: [])
      store.give_feedback(earlier.id, verdict: "rejected", cause: "not the database")
      llm = FakeLlm.new(calls: calls, answer: answer)

      run_investigation(investigator(llm, store: store), endpoint: "POST /orders")

      task = only(llm.explorations)[:task]
      assert_includes task, "I#{earlier.id} (rejected)"
      assert_includes task, "Endpoint of interest: POST /orders"
    end
  end

  def test_the_usage_survives_redaction_in_what_is_remembered
    with_memory do |store|
      diagnosis = run_investigation(investigator(FakeLlm.new(calls: calls, answer: answer), store: store))

      usage = store.find(diagnosis.incident_id).diagnosis[:usage]

      assert_equal({ input: 400, output: 100, total: 500, unit: "tokens" }, usage)
    end
  end

  def test_without_a_store_nothing_is_recalled_or_remembered
    diagnosis = run_investigation(investigator(FakeLlm.new(calls: calls, answer: answer), store: nil))

    assert_nil diagnosis.incident_id
    assert_empty diagnosis.recalled
  end

  def test_the_question_and_service_reach_the_model_but_no_secret_does
    llm = FakeLlm.new(calls: calls, answer: answer)

    run_investigation(investigator(llm), question: "why do orders fail?")

    task = only(llm.explorations)[:task]
    assert_includes task, "Question: why do orders fail?"
    assert_includes task, "Service: shop"
    refute_includes [ task, only(llm.conclusions)[:prompt], only(llm.explorations)[:system] ].join, "GEMINI_API_KEY"
  end
end
