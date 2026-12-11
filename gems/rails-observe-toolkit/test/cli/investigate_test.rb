require "test_helper"
require "rails_observe/toolkit/mcp"

class CliInvestigateTest < Minitest::Test
  Cli = RailsObserve::Toolkit::Cli
  Investigation = RailsObserve::Toolkit::Investigation
  Memory = RailsObserve::Toolkit::Memory
  Backends = Struct.new(:metrics, :traces, :source, :llm, :memory)
  NOW = Time.utc(2026, 12, 10, 12, 0, 0)

  SETTINGS = <<~YAML.freeze
    service: shop
    llm:
      provider: gemini
      model: test-model
      api_key_env: GEMINI_API_KEY
      allowed_services: [shop]
  YAML

  def failing_trace
    stack = "/rails/app/services/place_order.rb:43:in 'PlaceOrder#discount_percent': boom (NoMethodError)\n\tfrom /rails/app/services/place_order.rb:20:in 'PlaceOrder#call'"
    trace(1, span("a1", "POST /orders", from: 0, length: 10, kind: :server, status: :error, events: [ exception_event("NoMethodError", "undefined method 'percent_off' for nil", stack) ]))
  end

  def answer
    {
      "summary" => "Unknown coupons crash checkout.", "could_not_check" => [ "no logs" ],
      "hypotheses" => [ { "title" => "Unknown coupon crashes checkout", "explanation" => "percent_off is called on nil", "confidence" => "high", "supporting" => [ "F1", "F2" ],
                          "what_would_confirm" => "reproduce with an unknown coupon", "suggested_actions" => [ "guard the nil coupon" ] } ]
    }
  end

  def fake_llm(**overrides)
    FakeLlm.new(**{ calls: [ [ "slowest_endpoints", {} ], [ "explain_exceptions", {} ] ], answer: answer }.merge(overrides))
  end

  def run_cli(*argv, settings: SETTINGS, llm: fake_llm, store: nil)
    out = StringIO.new
    err = StringIO.new
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, Cli::Config::FILENAME), settings)
      metrics = FakeAdapters::Metrics.new(latency: [ series(name: "latency_p95", labels: { "endpoint" => "POST /orders" }, values: [ 390, 400, 410 ]) ])
      memory = store || Memory::Store.open(path: File.join(dir, "memory.sqlite3"), policy: RailsObserve::Toolkit::Redaction::Policy.new, now: -> { NOW })
      backends = Backends.new(metrics, FakeAdapters::Traces.new(traces: [ failing_trace ]), nil, llm, memory)
      status = Cli::App.new(env: {}, out: out, err: err, cwd: dir, now: -> { NOW }, backends: backends).run(argv)
      result = yield(memory) if block_given?
      [ status, out.string, err.string, result ]
    end
  end

  # ---- investigate

  def test_prints_the_hypothesis_beside_the_evidence_it_cites_and_what_it_cost
    status, out, = run_cli("investigate", "why do orders fail?")

    assert_equal 0, status
    assert_includes out, "Question: why do orders fail?"
    assert_includes out, "1. [high] Unknown coupon crashes checkout"
    assert_includes out, "supports  F1:"
    assert_includes out, "supports  F2: NoMethodError"
    assert_includes out, "suggested (not run by this tool):"
    assert_includes out, "Used 500 tokens (400 in, 100 out)."
    assert_includes out, "Remembered as incident 1"
    assert_includes out, "no logs"
  end

  def test_the_question_has_a_default
    llm = fake_llm
    run_cli("investigate", llm: llm)

    assert_includes llm.explorations.first[:task], "Question: What is wrong with shop right now?"
  end

  def test_json_output_has_the_diagnosis_evidence_and_queries
    _, out, = run_cli("investigate", "--json", "why?")

    result = JSON.parse(out)["result"]
    assert_equal "Unknown coupon crashes checkout", result.dig("hypotheses", 0, "title")
    assert_equal %w[F1 F2], result["evidence"].map { |entry| entry["id"] }
    assert result["queries"].any?
    assert_equal [ 500, "tokens" ], [ result.dig("usage", "total"), result.dig("usage", "unit") ]
  end

  def test_the_evidence_flag_lists_the_queries_run
    _, out, = run_cli("investigate", "--evidence", "why?")

    assert_includes out, "Queries run"
  end

  def test_a_service_outside_the_allowed_list_is_refused_with_exit_2_and_the_model_is_never_called
    llm = fake_llm

    status, out, err = run_cli("investigate", "--service", "billing", llm: llm)

    assert_equal 2, status
    assert_equal "", out
    assert_includes err, "llm.allowed_services"
    assert_empty llm.explorations
  end

  def test_without_llm_settings_it_says_what_to_add
    status, _, err = run_cli("investigate", settings: "service: shop\n")

    assert_equal 2, status
    assert_includes err, "llm:"
  end

  def test_a_question_that_is_too_long_is_refused
    status, _, err = run_cli("investigate", "x" * 501)

    assert_equal 2, status
    assert_includes err, "longer than 500"
  end

  def test_a_failing_provider_exits_1_with_the_reason
    llm = fake_llm(failure: Investigation::ProviderError.new("RateLimitError: quota exceeded"))

    status, _, err = run_cli("investigate", "why?", llm: llm)

    assert_equal 1, status
    assert_includes err, "quota exceeded"
  end

  def test_an_unusable_answer_exits_1
    status, _, err = run_cli("investigate", "why?", llm: fake_llm(answer: "no idea"))

    assert_equal 1, status
    assert_includes err, "not valid JSON"
  end

  def test_a_missing_gem_is_a_usage_problem_that_says_how_to_install_it
    broken = Object.new
    broken.define_singleton_method(:explore) { |**| raise RailsObserve::Toolkit::DependencyMissing, "the ruby_llm gem is not installed" }

    status, _, err = run_cli("investigate", "why?", llm: broken)

    assert_equal 2, status
    assert_includes err, "ruby_llm"
  end

  def test_no_memory_neither_recalls_nor_remembers
    _, out, _, incidents = run_cli("investigate", "--no-memory", "why?") { |memory| memory.recent }

    refute_includes out, "Remembered as incident"
    assert_empty incidents
  end

  def test_an_endpoint_can_be_given_to_focus_the_investigation
    llm = fake_llm
    run_cli("investigate", "--endpoint", "POST /orders", "why?", llm: llm)

    assert_includes llm.explorations.first[:task], "Endpoint of interest: POST /orders"
  end

  # ---- feedback and incidents

  def test_feedback_confirms_an_incident_and_a_later_investigation_recalls_it
    Dir.mktmpdir do |dir|
      store = Memory::Store.open(path: File.join(dir, "m.sqlite3"), policy: RailsObserve::Toolkit::Redaction::Policy.new, now: -> { NOW })
      run_cli("investigate", "why?", store: store)

      status, out, = run_cli("feedback", "1", "confirm", "--cause", "unknown coupon", "--resolution", "PR 12", store: store)

      assert_equal 0, status
      assert_includes out, "Incident 1 is now confirmed."
      assert_equal [ "confirmed", "unknown coupon", "PR 12" ], [ store.find(1).status, store.find(1).cause, store.find(1).resolution ]
      _, second, = run_cli("investigate", "why again?", store: store)
      assert_includes second, "Remembered from earlier investigations"
      assert_includes second, "cause: unknown coupon"
      store.close
    end
  end

  def test_feedback_needs_a_known_incident_and_a_verdict
    [ [ "feedback" ], [ "feedback", "1" ], [ "feedback", "1", "maybe" ], [ "feedback", "99", "confirm" ] ].each do |argv|
      status, _, err = run_cli(*argv)

      assert_equal 2, status, "expected #{argv.inspect} to be refused"
      assert_includes err, "incident"
    end
  end

  def test_incidents_lists_newest_first_and_shows_one
    Dir.mktmpdir do |dir|
      store = Memory::Store.open(path: File.join(dir, "m.sqlite3"), policy: RailsObserve::Toolkit::Redaction::Policy.new, now: -> { NOW })
      run_cli("investigate", "first?", store: store)
      run_cli("investigate", "second?", store: store)

      _, list, = run_cli("incidents", store: store)
      _, one, = run_cli("incidents", "1", store: store)
      _, json, = run_cli("incidents", "--json", store: store)

      assert_operator list.index("   2  "), :<, list.index("   1  ")
      assert_includes one, "Incident 1  proposed  shop"
      assert_includes one, "Question: first?"
      assert_equal [ 2, 1 ], JSON.parse(json).map { |incident| incident["id"] }
      store.close
    end
  end

  def test_incidents_says_so_when_the_memory_is_empty_and_refuses_an_unknown_id
    _, out, = run_cli("incidents")
    status, _, err = run_cli("incidents", "42")

    assert_includes out, "holds no incidents yet"
    assert_equal 2, status
    assert_includes err, "no incident"
  end

  def test_the_help_lists_the_new_commands
    _, out, = run_cli("help")

    %w[investigate feedback incidents].each { |name| assert_includes out, name }
  end
end
