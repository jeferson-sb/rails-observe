require "test_helper"

class ExplainExceptionsTest < Minitest::Test
  Analyzer = Toolkit::Analyzers::ExplainExceptions
  Source = Toolkit::Source
  FIXTURES = File.expand_path("../fixtures", __dir__)
  APP_FILE = "app/services/place_order.rb".freeze

  def fixture_trace(release: nil)
    json = File.read(File.join(FIXTURES, "tempo_trace_error.json"))
    json = json.gsub("v2-bbbb222", release) if release
    Toolkit::Adapters::OtlpTraceParser.parse(JSON.parse(json))
  end

  def adapter(*traces, **options)
    FakeAdapters::Traces.new(traces: traces, **options)
  end

  def git(dir, *arguments, author: "Ana Dev")
    system("git", "-C", dir, "-c", "user.name=#{author}", "-c", "user.email=ana@example.com", *arguments, out: File::NULL, err: File::NULL) || raise("git #{arguments.join(' ')} failed")
  end

  # A repository holding the app file the fixture's stack trace points at, with line 43 as the failing line.
  def with_checkout(failing_line: "      coupon.percent_off")
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "app/services"))
      body = (1..60).map { |number| number == 43 ? failing_line : "      # line #{number}" }.join("\n") + "\n"
      File.write(File.join(dir, APP_FILE), body)
      git(dir, "init", "-q")
      git(dir, "add", ".")
      git(dir, "commit", "-q", "-m", "handle coupons")
      head = IO.popen([ "git", "-C", dir, "rev-parse", "HEAD" ], &:read).strip
      yield dir, head
    end
  end

  def explain(trace, source: nil, **options)
    Analyzer.new(traces: adapter(trace), source: source, **options).for_trace(trace)
  end

  # ---- what the telemetry alone says

  def test_explains_the_real_failed_request
    finding = only(explain(fixture_trace).findings)

    assert_equal :exception, finding.kind
    assert_equal "NoMethodError \"undefined method 'percent_off' for nil\" raised in PlaceOrder#discount_percent (app/services/place_order.rb:43), in 1 of 1 failed request(s) examined, release v2-bbbb222.", finding.claim
    assert_equal [ "NoMethodError", 1, 1, "v2-bbbb222" ], finding.data.values_at(:exception_class, :requests_affected, :requests_examined, :release)
    assert_equal({ kind: :app, path: APP_FILE, line: 43, label: "PlaceOrder#discount_percent" }, finding.data[:top_frame])
  end

  def test_the_status_the_request_ended_with_is_recorded_from_the_server_span
    trace = fixture_trace

    finding = only(explain(trace).findings)

    assert_equal 500, finding.data[:http_status]
    refute_includes finding.claim, "a client error"
  end

  def test_the_call_path_lists_the_apps_own_frames_in_order
    call_path = only(explain(fixture_trace).findings).data[:call_path]

    assert_equal "app/services/place_order.rb:43 PlaceOrder#discount_percent", call_path.first
    assert_equal "app/services/place_order.rb:20 PlaceOrder#call", call_path[1]
    assert(call_path.all? { |entry| entry.start_with?("app/") })
  end

  def test_the_fingerprint_is_the_one_the_in_app_gem_recorded_on_the_span
    trace = fixture_trace
    recorded = trace.root.attributes["rails_observe.exception.fingerprint"]

    assert_match(/\A\h{16}\z/, recorded)
    assert_equal recorded, only(explain(trace).findings).data[:fingerprint]
  end

  def test_without_a_recorded_fingerprint_it_is_computed_by_the_same_recipe
    trace = fixture_trace
    stripped_root = trace.root.with(attributes: trace.root.attributes.except("rails_observe.exception.fingerprint"))
    trace = trace.with(spans: trace.spans.map { |span| span.id == stripped_root.id ? stripped_root : span })

    computed = only(explain(trace).findings).data[:fingerprint]

    assert_equal Digest::SHA1.hexdigest("NoMethodError|app/services/place_order.rb|PlaceOrder#discount_percent")[0, 16], computed
  end

  def test_without_a_source_checkout_it_says_so_and_still_explains
    report = explain(fixture_trace)

    refute only(report.findings).data.key?(:code)
    assert_includes report.limits, "No source checkout is configured (source_root), so code context and blame are not shown."
  end

  # ---- with a checkout

  def test_shows_the_failing_code_who_changed_it_and_the_files_history
    with_checkout do |dir, _|
      finding = only(explain(fixture_trace, source: Source::Checkout.new(root: dir)).findings)

      code = finding.data[:code]
      assert_equal [ APP_FILE, "working tree" ], [ code[:path], code[:at] ]
      highlighted = code[:lines].find { |line| line[:highlight] }
      assert_equal [ 43, "      coupon.percent_off" ], [ highlighted[:number], highlighted[:text] ]
      assert_equal (38..48).to_a, code[:lines].map { |line| line[:number] }
      assert_equal [ "Ana Dev", "handle coupons", true ], finding.data[:blame].values_at(:author, :subject, :committed)
      assert_equal [ "handle coupons" ], finding.data[:recent_changes].map { |commit| commit[:subject] }
    end
  end

  def test_a_release_that_is_not_a_commit_is_flagged_because_the_code_may_not_be_what_ran
    with_checkout do |dir, _|
      report = explain(fixture_trace, source: Source::Checkout.new(root: dir))

      assert(report.limits.any? { |limit| limit.include?("Release v2-bbbb222 is not a commit in the checkout") })
    end
  end

  def test_when_the_release_is_a_commit_the_code_is_read_at_that_commit_not_from_the_working_tree
    with_checkout do |dir, sha|
      File.write(File.join(dir, APP_FILE), (1..60).map { |number| number == 43 ? "      coupon&.percent_off || 0" : "      # line #{number}" }.join("\n") + "\n")

      report = explain(fixture_trace(release: sha), source: Source::Checkout.new(root: dir))

      code = only(report.findings).data[:code]
      assert_equal "commit #{sha[0, 12]}", code[:at]
      assert_equal "      coupon.percent_off", code[:lines].find { |line| line[:highlight] }[:text] # the bug as deployed, not the local edit
      refute(report.limits.any? { |limit| limit.include?("not a commit") })
    end
  end

  def test_a_release_deployed_from_a_modified_tree_is_flagged
    with_checkout do |dir, sha|
      report = explain(fixture_trace(release: "#{sha}_uncommitted_ab12cd"), source: Source::Checkout.new(root: dir))

      assert(report.limits.any? { |limit| limit.include?("deployed from a modified tree") })
    end
  end

  def test_a_file_missing_from_the_checkout_becomes_a_note_not_an_error
    Dir.mktmpdir do |dir|
      report = explain(fixture_trace, source: Source::Checkout.new(root: dir))

      assert_equal :exception, only(report.findings).kind
      refute only(report.findings).data.key?(:code)
      assert_includes report.limits, "app/services/place_order.rb:43: app/services/place_order.rb is not in the checkout."
    end
  end

  def test_a_checkout_that_is_not_a_repository_gives_code_but_no_blame
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "app/services"))
      File.write(File.join(dir, APP_FILE), (1..60).map { |number| "      # line #{number}" }.join("\n"))

      report = explain(fixture_trace, source: Source::Checkout.new(root: dir))
      data = only(report.findings).data

      assert data.key?(:code)
      refute data.key?(:blame)
      assert_equal [], data[:recent_changes]
      assert(report.limits.any? { |limit| limit.include?("no blame or history is available") })
    end
  end

  def test_the_path_prefix_maps_container_paths_to_the_checkout
    finding = only(explain(fixture_trace, path_prefix: "/rails/").findings)
    unmapped = only(explain(fixture_trace, path_prefix: "/somewhere/else").findings)

    assert_equal APP_FILE, finding.data[:top_frame][:path]
    assert_equal :ruby, unmapped.data[:top_frame][:kind] # nothing is the app's own code, so nothing is read from the checkout
  end

  # ---- cleaning

  def test_the_message_is_cleaned_of_personal_data
    leaking = span("a1", "POST /signup", from: 0, length: 10, kind: :server, status: :error, events: [
      exception_event("ActiveRecord::RecordInvalid", "Validation failed: Email ana@example.com has already been taken, token=abc123", "/rails/app/models/user.rb:9:in 'User#save!'")
    ])

    finding = only(explain(trace(1, leaking)).findings)

    assert_includes finding.data[:message], "[email]"
    refute_includes JSON.generate(finding.to_h), "ana@example.com"
    refute_includes JSON.generate(finding.to_h), "abc123"
  end

  def test_blame_carries_a_name_and_never_an_email
    with_checkout do |dir, _|
      finding = only(explain(fixture_trace, source: Source::Checkout.new(root: dir)).findings)

      refute_includes JSON.generate(finding.to_h), "ana@example.com"
    end
  end

  # ---- grouping and noise

  def test_the_same_exception_in_several_requests_is_one_finding_with_a_count
    first = fixture_trace
    second = first.with(id: "b" * 32)
    other = trace(3, span("c1", "GET /x", from: 0, length: 5, kind: :server))

    finding = only(Analyzer.new(traces: adapter(first, second, other)).for_endpoint(window: window, endpoint: "POST /orders", sample: 5).findings)

    assert_equal [ 2, 3 ], finding.data.values_at(:requests_affected, :requests_examined)
    assert_includes finding.claim, "in 2 of 3 failed request(s) examined"
    assert_equal [ first.id, second.id ], finding.data[:trace_ids]
  end

  def test_different_exceptions_are_separate_findings_most_frequent_first
    crash = fixture_trace
    timeout = trace("d", span("d1", "GET /slow", from: 0, length: 5, kind: :server, status: :error, events: [
      exception_event("Timeout::Error", "execution expired", "/rails/app/services/report.rb:12:in 'Report#build'")
    ]))

    report = Analyzer.new(traces: adapter(crash, crash.with(id: "b" * 32), timeout)).for_endpoint(window: window, sample: 5)

    assert_equal [ "NoMethodError", "Timeout::Error" ], report.findings.map { |finding| finding.data[:exception_class] }
    assert_equal [ 2, 1 ], report.findings.map { |finding| finding.data[:requests_affected] }
  end

  def test_an_exception_recorded_on_several_spans_of_one_trace_is_counted_once
    stack = "/rails/app/models/order.rb:30:in 'Order#total'"
    event = exception_event("ZeroDivisionError", "divided by 0", stack)
    root = span("a1", "GET /orders", from: 0, length: 20, kind: :server, status: :error, events: [ event ])
    inner = span("a2", "Order#total", from: 1, length: 5, parent: "a1", status: :error, events: [ event ])

    findings = explain(trace(1, root, inner)).findings

    assert_equal 1, only(findings).data[:requests_affected]
  end

  def test_failed_requests_without_an_exception_event_are_reported_as_such
    handled = trace(1, span("a1", "POST /orders", from: 0, length: 10, kind: :server, status: :error))

    report = explain(handled)

    assert_empty report.findings
    assert_includes report.limits, "None of the 1 failed request(s) recorded an exception event; the failure may be a handled error response."
  end

  def test_the_limit_caps_the_number_of_findings
    traces = (1..4).map { |index| trace(index, span("s#{index}", "GET /x", from: 0, length: 5, kind: :server, status: :error, events: [ exception_event("Error#{index}", "boom", "/rails/app/a#{index}.rb:1:in 'A#b'") ])) }

    report = Analyzer.new(traces: adapter(*traces)).for_endpoint(window: window, sample: 5, limit: 2)

    assert_equal 2, report.findings.size
  end

  # ---- stack text

  def test_parses_ruby_error_output_with_highlight_lines_and_old_style_labels
    stack = <<~TEXT
      /rails/app/models/order.rb:8:in `total': divided by 0 (ZeroDivisionError)

      ......
      ^^^^^
      \tfrom /usr/local/bundle/ruby/3.4.0/gems/activerecord-8.1.4.1/lib/active_record/base.rb:5:in `block in save'
      \tfrom /usr/local/lib/ruby/3.4.0/net/http.rb:99:in 'Net::HTTP#request'
      \tfrom /rails/app/controllers/orders_controller.rb:14:in 'OrdersController#show'
    TEXT
    root = span("a1", "GET /orders/1", from: 0, length: 5, kind: :server, status: :error, events: [ exception_event("ZeroDivisionError", "divided by 0", stack) ])

    data = only(explain(trace(1, root)).findings).data

    assert_equal [ "app/models/order.rb:8 total", "app/controllers/orders_controller.rb:14 OrdersController#show" ], data[:call_path]
    assert_equal({ kind: :app, path: "app/models/order.rb", line: 8, label: "total" }, data[:top_frame])
  end

  def test_an_exception_with_no_stack_still_produces_a_finding_without_a_location
    root = span("a1", "GET /x", from: 0, length: 5, kind: :server, status: :error, events: [ exception_event("RuntimeError", "boom") ])

    finding = only(explain(trace(1, root)).findings)

    assert_nil finding.data[:top_frame]
    assert_equal "RuntimeError \"boom\" raised, in 1 of 1 failed request(s) examined, release v1.", finding.claim
  end

  def test_a_failure_whose_top_frame_is_a_gem_is_reported_with_the_gem_and_reads_no_source
    stack = "/usr/local/bundle/ruby/3.4.0/gems/rack-3.1.8/lib/rack/lint.rb:30:in 'Rack::Lint#call'"
    root = span("a1", "GET /x", from: 0, length: 5, kind: :server, status: :error, events: [ exception_event("Rack::Error", "bad", stack) ])
    reads = []
    source = Object.new.tap { |object| object.define_singleton_method(:snippet) { |*| reads << :snippet } }

    finding = only(explain(trace(1, root), source: source).findings)

    assert_includes finding.claim, "rack-3.1.8: lib/rack/lint.rb:30"
    assert_empty reads
  end

  # ---- plumbing

  def test_for_endpoint_searches_failed_requests_and_cites_the_search_and_each_trace
    adapter = adapter(fixture_trace)

    report = Analyzer.new(traces: adapter).for_endpoint(window: window, service: "shop", endpoint: "POST /orders", release: "v2-bbbb222", sample: 3)

    _, arguments = adapter.calls.first
    assert_equal [ true, "POST /orders", "shop", "v2-bbbb222", 3 ], arguments.values_at(:errors_only, :endpoint, :service, :release, :limit)
    assert_equal [ "search_traces", "get_trace" ], only(report.findings).evidence.map(&:operation)
  end

  def test_no_failed_requests_is_reported_as_nothing_examined
    report = Analyzer.new(traces: adapter).for_endpoint(window: window)

    assert_empty report.findings
    assert_includes report.limits, "No traces matched, so nothing could be examined."
  end

  def test_it_needs_the_traces_capability
    assert_raises(Toolkit::Unsupported) { Analyzer.new(traces: FakeAdapters::Metrics.new) }
  end

  def test_the_report_is_json_ready
    parsed = JSON.parse(JSON.generate(explain(fixture_trace).to_h))

    assert_equal "exception", parsed.dig("findings", 0, "kind")
    assert_includes parsed["limits"].join(" "), "pattern matching"
  end
end
