require "test_helper"
require "open3"
require "rails_observe/toolkit/cli"

class CliAppTest < Minitest::Test
  Cli = RailsObserve::Toolkit::Cli
  NOW = Time.utc(2026, 12, 10, 12, 0, 0)

  StaticBackends = Struct.new(:metrics, :traces, :source)

  class UnreachableMetrics < RailsObserve::Toolkit::Adapters::Base
    CAPABILITIES = %i[metrics deploys].freeze

    def initialize(error)
      @error = error
    end

    %i[latency throughput error_rate list_deploys].each do |operation|
      define_method(operation) { |**| raise @error }
    end
  end

  # Runs the CLI in a directory holding the given settings file (if any); returns [status, stdout, stderr].
  def cli(*argv, metrics: FakeAdapters::Metrics.new, traces: FakeAdapters::Traces.new, source: nil, config: "service: shop\n")
    out = StringIO.new
    err = StringIO.new
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, Cli::Config::FILENAME), config) if config
      app = Cli::App.new(env: {}, out: out, err: err, cwd: dir, now: -> { NOW }, backends: StaticBackends.new(metrics, traces, source))
      [ app.run(argv), out.string, err.string ]
    end
  end

  def latency(endpoint, values, release: nil)
    labels = { "endpoint" => endpoint }
    labels["release"] = release if release
    series(name: "latency_p95", labels: labels, values: values)
  end

  # ---- help and usage

  def test_help_lists_every_command_with_its_summary
    status, out, = cli("help")

    assert_equal 0, status
    %w[slow deploy-diff self-time repeated-queries explain deploys doctor].each { |name| assert_includes out, name }
    assert_includes out, "Every command only reads."
  end

  def test_no_arguments_prints_the_help
    status, out, = cli

    assert_equal 0, status
    assert_includes out, "Usage: rails-observe"
  end

  def test_version
    status, out, = cli("--version")

    assert_equal [ 0, "rails-observe #{RailsObserve::Toolkit::VERSION}\n" ], [ status, out ]
  end

  def test_a_command_help_shows_its_options
    status, out, = cli("slow", "--help")

    assert_equal 0, status
    assert_includes out, "Usage: rails-observe slow"
    assert_includes out, "--percentile"
    assert_includes out, "--window"
  end

  def test_help_for_a_command
    status, out, = cli("help", "self-time")

    assert_equal 0, status
    assert_includes out, "Usage: rails-observe self-time ENDPOINT"
  end

  def test_doctor_help_offers_only_the_options_that_apply_to_it
    _, out, = cli("doctor", "--help")

    assert_includes out, "--wait"
    assert_includes out, "--json"
    refute_includes out, "--window"
    refute_includes out, "--evidence"
  end

  def test_an_unknown_command_is_a_usage_error
    status, out, err = cli("explode")

    assert_equal 2, status
    assert_empty out
    assert_includes err, "unknown command \"explode\""
  end

  def test_an_unknown_option_is_a_usage_error_that_shows_the_help
    status, _, err = cli("slow", "--nope")

    assert_equal 2, status
    assert_includes err, "invalid option: --nope"
    assert_includes err, "Usage: rails-observe slow"
  end

  def test_a_bad_duration_is_a_usage_error
    status, _, err = cli("slow", "--window", "soon")

    assert_equal 2, status
    assert_includes err, "not a duration"
  end

  def test_a_missing_settings_file_given_explicitly_is_a_usage_error
    status, _, err = cli("--config", "nope.yml", "slow", config: nil)

    assert_equal 2, status
    assert_includes err, "no configuration file"
  end

  def test_a_command_that_needs_an_endpoint_says_so
    status, _, err = cli("self-time")

    assert_equal 2, status
    assert_includes err, "needs an endpoint"
  end

  # ---- slow

  def test_slow_prints_the_ranked_endpoints_and_what_it_could_not_check
    metrics = FakeAdapters::Metrics.new(latency: [ latency("POST /orders", [ 390, 400, 410 ]), latency("GET /orders", [ 20, 20, 20 ]) ])

    status, out, = cli("slow", metrics: metrics)

    assert_equal 0, status
    assert_includes out, "slow  service shop  2026-12-10 11:00:00Z to 2026-12-10 12:00:00Z"
    assert_includes out, "1. [slow_endpoint] POST /orders is #1 slowest: typical p95 400 ms"
    assert_includes out, "2. [slow_endpoint] GET /orders is #2 slowest"
    assert_includes out, "Limits (what this could not check):"
  end

  def test_slow_passes_its_options_to_the_analyzer
    metrics = FakeAdapters::Metrics.new

    cli("slow", "--window", "30m", "--service", "other", "--release", "v2", "--limit", "2", "--percentile", "0.99", metrics: metrics)

    _, arguments = metrics.calls.first
    assert_equal [ "other", "v2", 0.99 ], arguments.values_at(:service, :release, :percentile)
    assert_equal NOW - 1_800, arguments[:window].from
  end

  def test_the_service_defaults_to_the_one_in_the_settings_file
    metrics = FakeAdapters::Metrics.new

    cli("slow", metrics: metrics)

    assert_equal "shop", metrics.calls.first.last[:service]
  end

  def test_slow_with_no_data_says_so_instead_of_printing_nothing
    _, out, = cli("slow")

    assert_includes out, "No findings."
    assert_includes out, "No request metrics were found in the window."
  end

  def test_json_output_is_parseable_and_carries_the_window_and_the_limits
    metrics = FakeAdapters::Metrics.new(latency: [ latency("GET /x", [ 50, 50, 50 ]) ])

    _, out, = cli("slow", "--json", metrics: metrics)
    parsed = JSON.parse(out)

    assert_equal [ "slow", "shop" ], [ parsed["command"], parsed["service"] ]
    assert_equal "2026-12-10T11:00:00Z", parsed["window"]["from"]
    assert_equal "slow_endpoint", parsed.dig("result", "findings", 0, "kind")
    assert_kind_of Array, parsed.dig("result", "limits")
  end

  def test_evidence_lists_the_queries_each_finding_cites
    metrics = FakeAdapters::Metrics.new(latency: [ latency("GET /x", [ 50, 50, 50 ]) ])

    _, plain, = cli("slow", metrics: metrics)
    _, detailed, = cli("slow", "--evidence", metrics: metrics)

    refute_includes plain, "evidence:"
    assert_includes detailed, "evidence: metrics latency_p95"
    assert_includes detailed, "fake: latency_p95"
  end

  # ---- deploy-diff, deploys

  def releases
    [ deploy("v1", minutes_in: 0), deploy("v2", minutes_in: 30) ]
  end

  def test_deploys_output_is_redacted_when_a_release_name_carries_a_secret
    metrics = FakeAdapters::Metrics.new(deploys: [ deploy("v1-token=abc123", minutes_in: 0) ])

    _, out, = cli("deploys", "--json", metrics: metrics)

    refute_includes out, "abc123"
    assert_includes out, "[redacted]"
  end

  def test_deploy_diff_reports_a_regression
    metrics = FakeAdapters::Metrics.new(
      deploys: releases,
      latency: [ latency("POST /orders", [ 25, 25, 25 ], release: "v1"), latency("POST /orders", [ 400, 400, 400 ], release: "v2") ]
    )

    status, out, = cli("deploy-diff", metrics: metrics)

    assert_equal 0, status
    assert_includes out, "[latency_regression] POST /orders p95 latency rose from 25 ms on v1 to 400 ms on v2"
  end

  def test_deploy_diff_passes_releases_endpoint_and_thresholds
    metrics = FakeAdapters::Metrics.new(deploys: releases)

    cli("deploy-diff", "--before", "v1", "--after", "v2", "--endpoint", "POST /orders", "--min-ratio", "1.2", "--min-delta-ms", "5", metrics: metrics)

    latency_call = metrics.calls.find { |operation, _| operation == :latency }.last
    assert_equal "POST /orders", latency_call[:endpoint]
  end

  def test_deploy_diff_skips_quiet_endpoints_unless_the_traffic_threshold_is_lowered
    quiet = lambda do |release|
      series(name: "throughput", labels: { "endpoint" => "GET /rss", "release" => release }, values: [ 0.2, 0.2, 0.2 ], unit: "req/s")
    end
    metrics = FakeAdapters::Metrics.new(
      deploys: releases,
      latency: [ latency("GET /rss", [ 25, 25, 25 ], release: "v1"), latency("GET /rss", [ 400, 400, 400 ], release: "v2") ],
      throughput: [ quiet.call("v1"), quiet.call("v2") ]
    )

    _, default_out, = cli("deploy-diff", metrics: metrics)
    _, lowered_out, = cli("deploy-diff", "--min-requests-per-step", "2", metrics: metrics)

    assert_includes default_out, "GET /rss: too little traffic to compare"
    assert_includes lowered_out, "[latency_regression] GET /rss p95 latency rose"
  end

  def test_deploy_diff_with_one_release_explains_why_there_is_nothing_to_compare
    metrics = FakeAdapters::Metrics.new(deploys: [ deploy("v1", minutes_in: 0) ])

    _, out, = cli("deploy-diff", metrics: metrics)

    assert_includes out, "Only one release (v1) was seen in the window"
  end

  def test_deploys_lists_releases_oldest_first
    metrics = FakeAdapters::Metrics.new(deploys: [ deploy("v1", minutes_in: 0, before_window: true), deploy("v2", minutes_in: 30) ])

    status, out, = cli("deploys", metrics: metrics)

    assert_equal 0, status
    assert_match(/v1  first seen 2026-12-10 12:00:00Z  \(to within 15s\)  \(already running/, out)
    assert_match(/v2  first seen 2026-12-10 12:30:00Z/, out)
  end

  def test_deploys_json_and_the_empty_case
    metrics = FakeAdapters::Metrics.new(deploys: [ deploy("v1", minutes_in: 0) ])

    _, json, = cli("deploys", "--json", metrics: metrics)
    _, empty, = cli("deploys")

    assert_equal [ "v1", false ], JSON.parse(json).dig("result", 0).values_at("release", "before_window")
    assert_includes empty, "No releases served requests in this window."
  end

  # ---- self-time, repeated-queries

  def slow_checkout
    root = span("a1", "POST /orders", from: 0, length: 400, kind: :server)
    tax = span("b1", "tax_calculator.ecommerce", from: 10, length: 350, parent: "a1")
    trace(1, root, tax)
  end

  def test_self_time_names_the_span_that_spends_the_time
    traces = FakeAdapters::Traces.new(traces: [ slow_checkout ])

    status, out, = cli("self-time", "POST /orders", "--min-duration-ms", "300", "--release", "v2", traces: traces)

    assert_equal 0, status
    assert_includes out, "[self_time_hotspot]"
    assert_includes out, "tax_calculator.ecommerce itself"
    arguments = traces.calls.first.last
    assert_equal [ "POST /orders", 300.0, "v2", "shop" ], arguments.values_at(:endpoint, :min_duration_ms, :release, :service)
  end

  def test_repeated_queries_finds_a_loop
    statement = 'SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = ?'
    root = span("a1", "GET /orders", from: 0, length: 300, kind: :server)
    queries = Array.new(30) { |index| span(index + 100, "SELECT order_items", from: index, length: 1, parent: "a1", kind: :client, attributes: { "db.statement" => statement }) }
    traces = FakeAdapters::Traces.new(traces: [ trace(1, root, *queries) ])

    status, out, = cli("repeated-queries", "GET /orders", "--threshold", "10", traces: traces)

    assert_equal 0, status
    assert_includes out, "ran 30 times per request"
  end

  # ---- explain

  def failed_checkout_trace
    json = File.read(File.expand_path("../fixtures/tempo_trace_error.json", __dir__))
    Toolkit::Adapters::OtlpTraceParser.parse(JSON.parse(json))
  end

  def with_source_repo
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "app/services"))
      File.write(File.join(dir, "app/services/place_order.rb"), (1..60).map { |number| number == 43 ? "      coupon.percent_off" : "      # line #{number}" }.join("\n") + "\n")
      [ %w[init -q], %w[add .], [ "commit", "-q", "-m", "handle coupons" ] ].each do |arguments|
        system("git", "-C", dir, "-c", "user.name=Ana Dev", "-c", "user.email=ana@example.com", *arguments, out: File::NULL, err: File::NULL) || raise("git failed")
      end
      yield Toolkit::Source::Checkout.new(root: dir)
    end
  end

  def test_explain_shows_the_exception_the_failing_code_and_who_changed_it
    traces = FakeAdapters::Traces.new(traces: [ failed_checkout_trace ])

    with_source_repo do |source|
      status, out, = cli("explain", "--endpoint", "POST /orders", traces: traces, source: source)

      assert_equal 0, status
      assert_includes out, "[exception] NoMethodError"
      assert_includes out, "call path: app/services/place_order.rb:43 PlaceOrder#discount_percent  <-  app/services/place_order.rb:20 PlaceOrder#call"
      assert_includes out, "code (app/services/place_order.rb, read from working tree):"
      assert_includes out, "> 43 |       coupon.percent_off"
      assert_includes out, "last changed: Ana Dev on "
      assert_includes out, "\"handle coupons\""
      assert_includes out, "recent changes to app/services/place_order.rb:"
    end
  end

  def test_explain_passes_its_options_and_asks_for_failed_requests_only
    traces = FakeAdapters::Traces.new

    cli("explain", "--endpoint", "POST /orders", "--release", "v2", "--sample", "4", "--limit", "2", traces: traces)

    arguments = traces.calls.first.last
    assert_equal [ true, "POST /orders", "v2", "shop", 4 ], arguments.values_at(:errors_only, :endpoint, :release, :service, :limit)
  end

  def test_explain_one_trace_by_id
    trace = failed_checkout_trace
    traces = FakeAdapters::Traces.new(traces: [ trace ])

    status, out, = cli("explain", "--trace", trace.id, traces: traces)

    assert_equal 0, status
    assert_includes out, "[exception] NoMethodError"
    assert_equal [ :get_trace ], traces.calls.map(&:first)
  end

  def test_explain_without_a_checkout_says_what_is_missing
    traces = FakeAdapters::Traces.new(traces: [ failed_checkout_trace ])

    _, out, = cli("explain", traces: traces)

    assert_includes out, "No source checkout is configured (source_root)"
    refute_includes out, "code ("
  end

  def test_explain_json_includes_the_code_as_data
    traces = FakeAdapters::Traces.new(traces: [ failed_checkout_trace ])

    with_source_repo do |source|
      _, out, = cli("explain", "--json", traces: traces, source: source)

      finding = JSON.parse(out).dig("result", "findings", 0)
      assert_equal "exception", finding["kind"]
      assert_equal 43, finding.dig("data", "code", "lines").find { |line| line["highlight"] }["number"]
    end
  end

  # ---- failures from the backends

  def test_an_unreachable_backend_exits_1_with_a_hint_and_no_backtrace
    error = RailsObserve::Toolkit::Transport::ConnectionFailed.new("could not reach prometheus: connection refused")

    status, out, err = cli("slow", metrics: UnreachableMetrics.new(error))

    assert_equal 1, status
    assert_empty out
    assert_includes err, "could not reach prometheus"
    assert_includes err, "rails-observe doctor"
    refute_includes err, ".rb:"
  end

  def test_an_exhausted_budget_exits_1_and_says_how_to_raise_it
    error = RailsObserve::Toolkit::Transport::BudgetExceeded.new("call budget of 40 spent")

    status, _, err = cli("slow", metrics: UnreachableMetrics.new(error))

    assert_equal 1, status
    assert_includes err, "max_calls"
  end

  def test_a_rejected_query_exits_1_with_the_backends_message
    error = RailsObserve::Toolkit::QueryRejected.new("bad_data: parse error")

    status, _, err = cli("slow", metrics: UnreachableMetrics.new(error))

    assert_equal 1, status
    assert_includes err, "the backend rejected the query: bad_data: parse error"
  end

  def test_a_missing_capability_is_a_usage_error
    status, _, err = cli("self-time", "GET /x", traces: FakeAdapters::Metrics.new)

    assert_equal 2, status
    assert_includes err, "needs the traces capability"
  end

  def test_debug_shows_the_backtrace
    error = RailsObserve::Toolkit::Transport::HttpError.new(status: 500, body: "boom").tap { |e| e.set_backtrace([ "somewhere.rb:1:in 'x'" ]) }

    _, _, plain = cli("slow", metrics: UnreachableMetrics.new(error))
    _, _, debug = cli("--debug", "slow", metrics: UnreachableMetrics.new(error))

    refute_includes plain, "somewhere.rb"
    assert_includes debug, "somewhere.rb"
  end

  # ---- the real executable

  def test_the_executable_runs_without_any_gems
    lib = File.expand_path("../../lib", __dir__)
    exe = File.expand_path("../../exe/rails-observe", __dir__)

    out, status = Open3.capture2("ruby", "-I", lib, exe, "--version")

    assert status.success?
    assert_equal "rails-observe #{RailsObserve::Toolkit::VERSION}\n", out
  end
end
