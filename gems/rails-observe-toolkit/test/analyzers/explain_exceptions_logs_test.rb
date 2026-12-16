require "test_helper"

# The exception analyzer on the logs: the same grouping, app-frame and code logic as on traces, fed by the gem's
# `exception.reported` events instead of span events.
class ExplainExceptionsLogsTest < Minitest::Test
  Explain = RailsObserve::Toolkit::Analyzers::ExplainExceptions

  FRAMES = [
    { "kind" => "app", "path" => "app/services/place_order.rb", "line" => 43, "label" => "PlaceOrder#discount_percent", "package" => nil },
    { "kind" => "app", "path" => "app/services/place_order.rb", "line" => 20, "label" => "PlaceOrder#call", "package" => nil },
    { "kind" => "gem", "path" => "lib/active_record.rb", "line" => 5, "label" => "find", "package" => "activerecord-8.1" }
  ].freeze

  def crash(trace_id: nil, release: "v1", at: 0, message: "undefined method 'percent_off' for nil", fingerprint: "fp1", http_status: nil)
    payload = { "exception_class" => "NoMethodError", "message" => message, "fingerprint" => fingerprint, "top_frame" => FRAMES.first, "frames" => FRAMES }
    payload["http_status"] = http_status if http_status
    log_event("exception.reported", trace_id: trace_id, release: release, at: at, payload: payload)
  end

  def explain(*events, source: nil, **options)
    logs = FakeAdapters::Logs.new(events: events)
    report = Explain.new(logs: logs, source: source).for_logs(window: window, service: "shop", **options)
    [ report, logs ]
  end

  def test_groups_reported_exceptions_by_fingerprint_most_requests_first
    report, = explain(crash(trace_id: "a" * 32), crash(trace_id: "b" * 32), crash(trace_id: "c" * 32, fingerprint: "fp2", message: "other"))

    assert_equal %w[fp1 fp2], report.findings.map { |finding| finding.data[:fingerprint] }
    assert_equal [ 2, 1 ], report.findings.map { |finding| finding.data[:requests_affected] }
  end

  # Found by running the toolkit on a second app: a RecordNotFound that the app answers with a 404 on purpose was listed
  # like a crash, and ahead of nothing only because nothing else had happened.
  def test_exceptions_rails_answers_with_a_4xx_are_listed_after_server_errors_even_when_more_frequent
    report, = explain(
      crash(trace_id: "a" * 32, fingerprint: "not_found", http_status: 404), crash(trace_id: "b" * 32, fingerprint: "not_found", http_status: 404),
      crash(trace_id: "c" * 32, fingerprint: "not_found", http_status: 404), crash(trace_id: "d" * 32, fingerprint: "bug", http_status: 500)
    )

    assert_equal %w[bug not_found], report.findings.map { |finding| finding.data[:fingerprint] }
    assert_equal [ 500, 404 ], report.findings.map { |finding| finding.data[:http_status] }
  end

  def test_the_claim_for_a_client_error_says_rails_answers_it_with_that_status
    report, = explain(crash(trace_id: "a" * 32, http_status: 404))

    claim = only(report.findings).claim

    assert_includes claim, "release v1, answered with HTTP 404 (a client error)."
  end

  def test_the_claim_for_a_server_error_is_unchanged_and_still_records_its_status
    report, = explain(crash(trace_id: "a" * 32, http_status: 500))

    finding = only(report.findings)

    assert_includes finding.claim, "in 1 of 1 exception event(s) examined, release v1."
    assert_equal 500, finding.data[:http_status]
  end

  def test_events_from_an_older_gem_without_a_status_keep_their_order_and_have_no_status
    report, = explain(crash(trace_id: "a" * 32), crash(trace_id: "b" * 32), crash(trace_id: "c" * 32, fingerprint: "fp2"))

    assert_equal %w[fp1 fp2], report.findings.map { |finding| finding.data[:fingerprint] }
    assert_nil report.findings.first.data[:http_status]
  end

  def test_a_group_with_a_mix_of_client_and_server_statuses_counts_as_a_server_error
    report, = explain(
      crash(trace_id: "a" * 32, fingerprint: "all_4xx", http_status: 404), crash(trace_id: "b" * 32, fingerprint: "all_4xx", http_status: 404),
      crash(trace_id: "c" * 32, fingerprint: "all_4xx", http_status: 404),
      crash(trace_id: "d" * 32, fingerprint: "mixed", http_status: 404), crash(trace_id: "e" * 32, fingerprint: "mixed", http_status: 500)
    )

    assert_equal %w[mixed all_4xx], report.findings.map { |finding| finding.data[:fingerprint] }
  end

  def test_the_finding_names_the_exception_the_top_app_frame_and_the_call_path
    report, = explain(crash(trace_id: "a" * 32))

    finding = only(report.findings)
    assert_equal :exception, finding.kind
    assert_equal "NoMethodError", finding.data[:exception_class]
    assert_equal({ kind: :app, path: "app/services/place_order.rb", line: 43, label: "PlaceOrder#discount_percent" }, finding.data[:top_frame])
    assert_equal [ "app/services/place_order.rb:43 PlaceOrder#discount_percent", "app/services/place_order.rb:20 PlaceOrder#call" ], finding.data[:call_path]
    assert_includes finding.claim, "in 1 of 1 exception event(s) examined, release v1."
    assert_equal [ "a" * 32 ], finding.data[:trace_ids]
  end

  def test_the_same_request_reported_twice_counts_once_and_events_without_a_trace_each_count
    report, = explain(crash(trace_id: "a" * 32), crash(trace_id: "a" * 32, at: 1), crash(at: 2), crash(at: 3))

    finding = only(report.findings)
    assert_equal 3, finding.data[:requests_affected]
    assert_equal 4, finding.data[:requests_examined]
    assert_equal [ "a" * 32 ], finding.data[:trace_ids]
  end

  def test_the_release_is_the_one_most_events_carry
    report, = explain(crash(release: "v2"), crash(release: "v2", at: 1), crash(release: "v1", at: 2))

    assert_equal "v2", only(report.findings).data[:release]
  end

  def test_the_message_is_scrubbed_like_a_trace_message
    report, = explain(crash(message: "Email ana@example.com is taken"))

    refute_includes only(report.findings).claim, "ana@example.com"
  end

  def test_one_search_is_made_and_cited_with_the_query_that_found_the_events
    report, logs = explain(crash, release: "v1", sample: 50)

    call = only(logs.calls)
    assert_equal [ "shop", "v1", "exception.reported", 50 ], [ call[:service], call[:release], call[:event], call[:limit] ]
    evidence = only(only(report.findings).evidence)
    assert_equal "search_logs", evidence.operation
    assert evidence.query
  end

  def test_no_events_is_said_and_not_reported_as_all_fine
    report, = explain

    assert_empty report.findings
    assert_includes report.limits, "No exception.reported events were found in the window."
  end

  def test_a_full_page_of_events_says_older_ones_were_not_read
    report, = explain(crash, crash(at: 1), sample: 2)

    assert(report.limits.any? { |note| note.include?("Only the newest 2 events were read") })
  end

  def test_an_event_without_a_stack_is_still_reported_without_a_top_frame
    bare = log_event("exception.reported", payload: { "exception_class" => "Timeout::Error", "message" => "slow", "frames" => [] })

    report, = explain(bare)

    finding = only(report.findings)
    assert_nil finding.data[:top_frame]
    assert_match(/\A\h{16}\z/, finding.data[:fingerprint])
  end

  def test_the_code_context_comes_from_the_checkout_just_as_for_traces
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "app/services"))
      File.write(File.join(dir, "app/services/place_order.rb"), (1..60).map { |number| "  line #{number}" }.join("\n") + "\n")
      source = RailsObserve::Toolkit::Source::Checkout.new(root: dir)

      report, = explain(crash(trace_id: "a" * 32), source: source)

      code = only(report.findings).data[:code]
      assert_equal "app/services/place_order.rb", code[:path]
      assert_equal [ 43 ], code[:lines].select { |line| line[:highlight] }.map { |line| line[:number] }
      assert(report.limits.any? { |note| note.include?("Release v1 is not a commit in the checkout") })
    end
  end

  def test_a_log_event_without_a_release_says_the_log_events_carry_none
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "app/services"))
      File.write(File.join(dir, "app/services/place_order.rb"), (1..60).map { |number| "  line #{number}" }.join("\n") + "\n")

      report, = explain(crash(release: nil), source: RailsObserve::Toolkit::Source::Checkout.new(root: dir))

      assert(report.limits.any? { |note| note.start_with?("The log events carry no release") })
    end
  end

  def test_needs_the_logs_capability_and_a_logs_backend
    assert_raises(Toolkit::Unsupported) { Explain.new(logs: FakeAdapters::Traces.new) }
    assert_raises(Toolkit::Unsupported) { Explain.new(traces: FakeAdapters::Traces.new).for_logs(window: window, service: "shop") }
    assert_raises(Toolkit::Unsupported) { Explain.new(logs: FakeAdapters::Logs.new).for_endpoint(window: window) }
  end

  # ---- the same exception from either family

  def trace_with_the_same_exception
    stack = "/rails/app/services/place_order.rb:43:in 'PlaceOrder#discount_percent': boom (NoMethodError)\n\tfrom /rails/app/services/place_order.rb:20:in 'PlaceOrder#call'"
    root = span("a1", "POST /orders", from: 0, length: 10, kind: :server, status: :error, attributes: { "rails_observe.exception.fingerprint" => "fp1" },
      events: [ exception_event("NoMethodError", "undefined method 'percent_off' for nil", stack) ])
    trace("a" * 32, root)
  end

  def test_the_same_exception_gives_the_same_finding_from_traces_and_from_logs
    from_traces = Explain.new(traces: FakeAdapters::Traces.new(traces: [ trace_with_the_same_exception ])).for_endpoint(window: window, service: "shop")
    from_logs, = explain(crash(trace_id: "a" * 32))

    traced = only(from_traces.findings).data
    logged = only(from_logs.findings).data
    %i[exception_class message fingerprint release top_frame call_path trace_ids requests_affected].each do |key|
      assert_equal traced[key], logged[key], "#{key} differs between the two families"
    end
  end
end
