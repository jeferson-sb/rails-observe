require "test_helper"

# The exception analyzer on an error tracker's issues (Sentry), and the check that matters for the phase: one exception, seen through
# traces, logs and Sentry, gives the same answer from the same analyzer.
class ExplainExceptionsIssuesTest < Minitest::Test
  Explain = RailsObserve::Toolkit::Analyzers::ExplainExceptions

  def explain(issues: [ issue ], events: { "1234" => error_event }, source: nil, **options)
    errors = FakeAdapters::Errors.new(issues: issues, events: events)
    report = Explain.new(errors: errors, source: source).for_issues(window: window, **options)
    [ report, errors ]
  end

  def test_each_issue_becomes_a_finding_with_the_exception_the_top_app_frame_and_the_trackers_counts
    report, = explain

    finding = only(report.findings)
    assert_equal :exception, finding.kind
    assert_equal "NoMethodError", finding.data[:exception_class]
    assert_equal({ kind: :app, path: "app/services/place_order.rb", line: 43, label: "discount_percent" }, finding.data[:top_frame])
    assert_equal [ "app/services/place_order.rb:43 discount_percent", "app/services/place_order.rb:20 call" ], finding.data[:call_path]
    assert_equal({ issue: "SHOP-1", events: 214, users: 31 }, finding.data[:tracker].slice(:issue, :events, :users))
    assert_includes finding.claim, "SHOP-1: 214 event(s) for 31 user(s)"
    assert_includes finding.claim, "Sentry issue(s) examined"
  end

  def test_the_most_frequent_issues_come_first_as_the_tracker_orders_them
    issues = [ issue("1", short_id: "SHOP-1", events: 500), issue("2", short_id: "SHOP-2", events: 5) ]
    events = { "1" => error_event("1", exception_class: "NoMethodError"), "2" => error_event("2", exception_class: "KeyError", message: "nope", frames: [ { path: "app/models/a.rb", line: 3, label: "x", in_app: true, module: nil } ]) }

    report, = explain(issues: issues, events: events)

    assert_equal [ "NoMethodError", "KeyError" ], report.findings.map { |finding| finding.data[:exception_class] }
  end

  def test_the_search_and_each_event_are_cited_as_evidence_with_the_issue_link
    report, errors = explain(release: "v2", sample: 3)

    assert_equal [ :list_issues, :get_event ], errors.calls.map(&:first)
    assert_equal 3, errors.calls.first.last[:limit]
    assert_equal "v2", errors.calls.first.last[:release]
    evidence = only(report.findings).evidence
    assert_equal [ "list_issues", "get_event" ], evidence.map(&:operation)
    assert_equal "https://sentry.io/organizations/acme/issues/1234/", evidence.last.url
  end

  def test_no_issues_is_said_and_not_reported_as_all_fine
    report, = explain(issues: [], events: {})

    assert_empty report.findings
    assert_includes report.limits, "No unresolved issues had events in the window."
  end

  def test_an_issue_whose_event_cannot_be_fetched_is_counted_not_hidden
    report, = explain(issues: [ issue("1"), issue("2", short_id: "SHOP-2") ], events: { "1" => error_event("1") })

    assert_equal 1, report.findings.size
    assert_includes report.limits, "1 issue(s) had no event that could be fetched."
  end

  def test_a_full_page_says_there_may_be_more_issues
    report, = explain(issues: [ issue("1"), issue("2") ], events: { "1" => error_event("1"), "2" => error_event("2", message: "x", frames: []) }, sample: 2)

    assert(report.limits.any? { |note| note.include?("Only the 2 most frequent issues were read") })
  end

  def test_an_absolute_container_path_on_an_app_frame_is_made_relative_to_the_app
    frames = [ { path: "/rails/app/services/place_order.rb", line: 43, label: "discount_percent", in_app: true, module: nil } ]

    report, = explain(events: { "1234" => error_event(frames: frames) })

    assert_equal "app/services/place_order.rb", only(report.findings).data.dig(:top_frame, :path)
  end

  def test_the_code_context_comes_from_the_checkout_as_for_the_other_sources
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "app/services"))
      File.write(File.join(dir, "app/services/place_order.rb"), (1..60).map { |number| "  line #{number}" }.join("\n") + "\n")

      report, = explain(source: RailsObserve::Toolkit::Source::Checkout.new(root: dir))

      code = only(report.findings).data[:code]
      assert_equal [ 43 ], code[:lines].select { |line| line[:highlight] }.map { |line| line[:number] }
    end
  end

  def test_needs_the_errors_capability_and_an_errors_backend
    assert_raises(Toolkit::Unsupported) { Explain.new(errors: FakeAdapters::Traces.new) }
    assert_raises(Toolkit::Unsupported) { Explain.new(traces: FakeAdapters::Traces.new).for_issues(window: window) }
  end

  # ---- one exception, three sources

  FRAMES = [
    { "kind" => "app", "path" => "app/services/place_order.rb", "line" => 43, "label" => "discount_percent", "package" => nil },
    { "kind" => "app", "path" => "app/services/place_order.rb", "line" => 20, "label" => "call", "package" => nil }
  ].freeze

  def from_traces
    stack = "/rails/app/services/place_order.rb:43:in 'discount_percent': boom (NoMethodError)\n\tfrom /rails/app/services/place_order.rb:20:in 'call'"
    root = span("a1", "POST /orders", from: 0, length: 10, kind: :server, status: :error, events: [ exception_event("NoMethodError", "boom", stack) ])
    Explain.new(traces: FakeAdapters::Traces.new(traces: [ trace("a" * 32, root) ])).for_endpoint(window: window, service: "shop")
  end

  def from_logs
    event = log_event("exception.reported", trace_id: "a" * 32, payload: { "exception_class" => "NoMethodError", "message" => "boom", "frames" => FRAMES })
    Explain.new(logs: FakeAdapters::Logs.new(events: [ event ])).for_logs(window: window, service: "shop")
  end

  def from_sentry
    explain(events: { "1234" => error_event(message: "boom", release: "v1", trace_id: "a" * 32) }).first
  end

  def test_the_same_exception_gives_the_same_finding_from_traces_logs_and_sentry
    findings = { traces: from_traces, logs: from_logs, sentry: from_sentry }.transform_values { |report| only(report.findings) }

    %i[exception_class message top_frame call_path].each do |key|
      values = findings.transform_values { |finding| finding.data[key] }
      assert_equal 1, values.values.uniq.size, "#{key} differs between sources: #{values.inspect}"
    end
    assert_equal %i[traces logs sentry], findings.keys
    assert(findings.values.all? { |finding| finding.kind == :exception && finding.evidence.any? })
  end

  def test_each_source_says_where_it_looked_so_the_evidence_is_checkable
    backends = { traces: from_traces, logs: from_logs, sentry: from_sentry }.transform_values { |report| only(report.findings).evidence.map(&:backend).uniq }

    assert_equal({ traces: [ "traces" ], logs: [ "logs" ], sentry: [ "errors" ] }, backends)
  end
end
