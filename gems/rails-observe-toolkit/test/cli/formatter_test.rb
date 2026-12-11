require "test_helper"
require "rails_observe/toolkit/cli"

class CliFormatterTest < Minitest::Test
  Formatter = RailsObserve::Toolkit::Cli::Formatter

  def finding(evidence: [])
    Toolkit::Finding.new(analyzer: "x", kind: :slow_endpoint, claim: "GET /x is slow.", data: {}, evidence: evidence)
  end

  def evidence
    Toolkit::Evidence.new(backend: "prometheus", operation: "latency_p95", filters: { service: "shop", endpoint: "GET /x" }, window: window, query: "histogram_quantile(...)", url: "http://grafana/q")
  end

  def test_a_report_lists_findings_then_limits
    report = Toolkit::Report.new(analyzer: "x", findings: [ finding, finding ], limits: [ "Only traced requests are counted." ])

    text = Formatter.report(report, command: "slow", window: window, service: "shop")

    assert_equal [ "slow  service shop  2026-12-10 12:00:00Z to 2026-12-10 13:00:00Z", "" ], text.lines.first(2).map(&:chomp)
    assert_includes text, "1. [slow_endpoint] GET /x is slow."
    assert_includes text, "2. [slow_endpoint] GET /x is slow."
    assert_includes text, "Limits (what this could not check):\n  - Only traced requests are counted."
  end

  def test_the_header_omits_the_service_when_there_is_none
    report = Toolkit::Report.new(analyzer: "x", findings: [], limits: [])

    assert_equal "slow  2026-12-10 12:00:00Z to 2026-12-10 13:00:00Z", Formatter.report(report, command: "slow", window: window, service: nil).lines.first.chomp
  end

  def test_no_findings_is_stated_and_no_empty_limits_section_is_printed
    report = Toolkit::Report.new(analyzer: "x", findings: [], limits: [])

    text = Formatter.report(report, command: "slow", window: window, service: "shop")

    assert_includes text, "No findings."
    refute_includes text, "Limits"
  end

  def test_evidence_is_shown_only_when_asked
    report = Toolkit::Report.new(analyzer: "x", findings: [ finding(evidence: [ evidence ]) ], limits: [])

    plain = Formatter.report(report, command: "slow", window: window, service: "shop")
    detailed = Formatter.report(report, command: "slow", window: window, service: "shop", evidence: true)

    refute_includes plain, "evidence:"
    assert_includes detailed, "evidence: prometheus latency_p95 (service=shop endpoint=GET /x) - histogram_quantile(...) - http://grafana/q"
  end

  def test_evidence_without_a_query_or_url_prints_just_what_it_has
    bare = Toolkit::Evidence.new(backend: "tempo", operation: "get_trace", filters: {}, window: window, query: nil, url: nil)
    report = Toolkit::Report.new(analyzer: "x", findings: [ finding(evidence: [ bare ]) ], limits: [])

    assert_equal "     evidence: tempo get_trace", Formatter.report(report, command: "x", window: window, service: nil, evidence: true).lines.last
  end

  def test_json_has_the_command_service_window_and_result
    parsed = JSON.parse(Formatter.json(command: "slow", window: window, service: "shop", result: { findings: [] }))

    assert_equal [ "slow", "shop", "2026-12-10T12:00:00Z", "2026-12-10T13:00:00Z", { "findings" => [] } ],
      [ parsed["command"], parsed["service"], parsed.dig("window", "from"), parsed.dig("window", "to"), parsed["result"] ]
  end

  def exception_finding(**extra)
    data = {
      call_path: [ "app/a.rb:9 A#run", "app/b.rb:3 B#call" ], top_frame: { path: "app/a.rb", line: 9, label: "A#run" },
      code: { path: "app/a.rb", at: "commit abc123def456", lines: [ { number: 8, text: "  x = 1", highlight: false }, { number: 9, text: "  x.boom", highlight: true }, { number: 10, text: "  y", highlight: false } ] },
      blame: { committed: true, commit: "abc123def456", author: "Ana Dev", date: "2026-12-10T10:00:00Z", subject: "add boom" },
      recent_changes: [ { commit: "abc123def456", date: "2026-12-10T10:00:00Z", author: "Ana Dev", subject: "add boom" } ]
    }.merge(extra)
    Toolkit::Finding.new(analyzer: "explain_exceptions", kind: :exception, claim: "NoMethodError raised.", data: data, evidence: [])
  end

  def test_an_exception_finding_shows_the_call_path_the_code_with_a_marker_and_who_changed_it
    report = Toolkit::Report.new(analyzer: "x", findings: [ exception_finding ], limits: [])

    text = Formatter.report(report, command: "explain", window: window, service: nil)

    assert_includes text, "     call path: app/a.rb:9 A#run  <-  app/b.rb:3 B#call"
    assert_includes text, "     code (app/a.rb, read from commit abc123def456):"
    assert_includes text, "         8 |   x = 1"
    assert_includes text, "       >  9 |   x.boom"
    assert_includes text, "     last changed: Ana Dev on 2026-12-10 in abc123def456: \"add boom\""
    assert_includes text, "     recent changes to app/a.rb:\n       abc123def456  2026-12-10  Ana Dev  add boom"
  end

  def test_an_uncommitted_line_is_reported_as_a_local_change
    report = Toolkit::Report.new(analyzer: "x", findings: [ exception_finding(blame: { committed: false }) ], limits: [])

    assert_includes Formatter.report(report, command: "explain", window: window, service: nil), "last changed: not committed yet (a local change)"
  end

  def test_an_exception_finding_without_source_data_prints_just_the_claim_and_the_call_path
    report = Toolkit::Report.new(analyzer: "x", findings: [ exception_finding(code: nil, blame: nil, recent_changes: nil).then { |finding| finding.with(data: finding.data.except(:code, :blame, :recent_changes)) } ], limits: [])

    text = Formatter.report(report, command: "explain", window: window, service: nil)

    assert_includes text, "call path:"
    refute_includes text, "code ("
    refute_includes text, "last changed"
  end

  def test_other_kinds_of_finding_get_no_exception_details
    report = Toolkit::Report.new(analyzer: "x", findings: [ finding ], limits: [])

    refute_includes Formatter.report(report, command: "slow", window: window, service: nil), "call path"
  end

  def test_deploys_are_aligned_and_flag_the_ones_already_running
    deploys = [ deploy("v1", minutes_in: 0, before_window: true), deploy("release-2", minutes_in: 30) ]

    text = Formatter.deploys(deploys, window: window, service: "shop")

    assert_includes text, "v1         first seen 2026-12-10 12:00:00Z  (to within 15s)  (already running when the window began; start is earlier)"
    assert_equal "release-2  first seen 2026-12-10 12:30:00Z  (to within 15s)", text.lines.last
  end

  def test_the_deploy_hash_is_json_ready_and_leaves_out_the_raw_payload
    hash = Formatter.deploy_hash(deploy("v1", minutes_in: 0))

    assert_equal [ "shop", "v1", "2026-12-10T12:00:00Z", false, 15 ], hash.values_at(:service, :release, :first_seen_at, :before_window, :resolution_seconds)
    refute hash.key?(:raw)
    assert_kind_of String, JSON.generate(hash)
  end
end
