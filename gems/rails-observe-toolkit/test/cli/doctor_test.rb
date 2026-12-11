require "test_helper"
require "rails_observe/toolkit/cli"

# Doctor against real HTTP servers standing in for Tempo and Prometheus, serving the real trace fixtures,
# so it goes through the real clients, adapters and parser.
class CliDoctorTest < Minitest::Test
  Cli = RailsObserve::Toolkit::Cli
  FIXTURES = File.expand_path("../fixtures", __dir__)
  Fingerprint = RailsObserve::Toolkit::Analyzers::SqlFingerprint

  def fixture_json(name)
    File.read(File.join(FIXTURES, name))
  end

  # The recorded trace has the statements Rails produced before masking; rewrite them as the gem now records them.
  def masked_trace
    data = JSON.parse(fixture_json("tempo_trace_ok.json"))
    each_attribute(data) { |attribute| attribute["value"]["stringValue"] = Fingerprint.call(attribute["value"]["stringValue"]) if attribute["key"] == "db.statement" }
    JSON.generate(data)
  end

  def without_resource_attribute(trace_json, key)
    data = JSON.parse(trace_json)
    data["batches"].each { |batch| batch["resource"]["attributes"].reject! { |attribute| attribute["key"] == key } }
    JSON.generate(data)
  end

  def each_attribute(data, &block)
    data["batches"].each { |batch| batch["scopeSpans"].each { |scope| scope["spans"].each { |span| (span["attributes"] || []).each(&block) } } }
  end

  def prometheus_handler(total: 12, labelled: 12, ready: true)
    lambda do |request|
      next [ ready ? 200 : 503, {}, ready ? "Prometheus Server is Ready.\n" : "Service Unavailable" ] if request.path == "/-/ready"

      count = request.query["query"].include?("service_version") ? labelled : total
      result = count.zero? ? [] : [ { "metric" => {}, "value" => [ 1_700_000_000, count.to_s ] } ]
      json_response({ "status" => "success", "data" => { "resultType" => "vector", "result" => result } })
    end
  end

  def tempo_handler(trace: masked_trace, traces: true, ready: true)
    search = { "traces" => traces ? [ { "traceID" => "1366a83a8b3f7007d03cc7c4ddc5321", "rootTraceName" => "POST /orders", "startTimeUnixNano" => "1796930907613297780", "durationMs" => 24 } ] : [] }
    lambda do |request|
      case request.path
      when "/ready" then [ ready ? 200 : 503, {}, ready ? "ready" : "Ingester not ready" ]
      when "/api/search" then json_response(search)
      else [ 200, { "Content-Type" => "application/json" }, trace ]
      end
    end
  end

  # Runs `doctor` against the given servers (nil means that backend is not configured).
  def doctor(*arguments, tempo: tempo_handler, prometheus: prometheus_handler, stop: [], settings: "")
    tempo_server = tempo && FakeHttpServer.new(&tempo)
    prometheus_server = prometheus && FakeHttpServer.new(&prometheus)
    out = StringIO.new
    err = StringIO.new
    yaml = +"service: ecommerce\n#{settings}backends:\n"
    yaml << "  tempo:\n    url: #{tempo_server.url}\n" if tempo_server
    yaml << "  prometheus:\n    url: #{prometheus_server.url}\n" if prometheus_server
    stop.each { |name| { tempo: tempo_server, prometheus: prometheus_server }.fetch(name).stop }

    Dir.mktmpdir do |dir|
      File.write(File.join(dir, Cli::Config::FILENAME), yaml)
      app = Cli::App.new(env: {}, out: out, err: err, cwd: dir, now: -> { Time.at(1_796_931_000) })
      [ app.run([ "doctor", *arguments ]), out.string, err.string ]
    end
  ensure
    tempo_server&.stop
    prometheus_server&.stop
  end

  def line(output, name)
    output.lines.find { |entry| entry.split[1] == name } or flunk("no #{name.inspect} line in:\n#{output}")
  end

  def test_everything_healthy_exits_0
    status, out, = doctor

    assert_equal 0, status
    %w[config prometheus tempo].each { |name| assert_match(/ok  +#{name}/, out) }
    assert_match(/ok  +span metrics +12 series/, out)
    assert_match(/ok  +release label +12 series carry service_version/, out)
    assert_match(/ok  +traces +found POST \/orders/, out)
    assert_match(/ok  +release tag +service.version is v1-aaaa111/, out)
    assert_match(/ok  +contract version +version 1/, out)
    assert_match(/ok  +sql masking +\d+ statements, none with literal values/, out)
    assert_match(/skip  +credentials/, out)
    assert_match(/0 warn, 0 failed/, out)
  end

  def test_an_unreachable_backend_fails_and_skips_the_checks_that_need_it
    status, out, = doctor(stop: [ :tempo ])

    assert_equal 1, status
    assert_match(/FAIL  +tempo +could not reach tempo/, out)
    assert_match(/skip  +traces +tempo is unreachable/, out)
    assert_match(/ok  +span metrics/, out)
  end

  def test_a_backend_that_is_reachable_but_not_ready_is_a_warning_not_a_failure
    status, out, = doctor(tempo: tempo_handler(ready: false))

    assert_equal 0, status
    assert_match(/warn  +tempo +reachable but not ready; it may still be starting/, out)
  end

  def test_wait_polls_until_the_backend_becomes_ready
    calls = 0
    flapping = lambda do |request|
      next [ (calls += 1) < 2 ? 503 : 200, {}, "x" ] if request.path == "/ready"

      tempo_handler.call(request)
    end

    status, out, = doctor("--wait", "5", tempo: flapping)

    assert_equal 0, status
    assert_match(/ok  +tempo +reachable and ready/, out)
    assert_operator calls, :>=, 2
  end

  def test_no_span_metrics_is_a_failure_that_names_the_likely_cause
    status, out, = doctor(prometheus: prometheus_handler(total: 0, labelled: 0))

    assert_equal 1, status
    assert_match(/FAIL  +span metrics +no traces_spanmetrics_calls_total series: is Tempo's metrics-generator on/, out)
  end

  def test_span_metrics_without_a_release_label_warn_that_release_comparison_will_find_nothing
    status, out, = doctor(prometheus: prometheus_handler(labelled: 0))

    assert_equal 0, status
    assert_match(/warn  +release label +no series has a service_version label/, out)
  end

  def test_no_recent_traces_is_a_warning
    status, out, = doctor(tempo: tempo_handler(traces: false))

    assert_equal 0, status
    assert_match(/warn  +traces +no requests were traced in the last hour/, out)
    refute_match(/release tag/, out)
  end

  def test_sql_statements_that_still_carry_values_are_flagged
    status, out, = doctor(tempo: tempo_handler(trace: fixture_json("tempo_trace_ok.json")))

    assert_equal 0, status
    assert_match(/warn  +sql masking +\d+ of \d+ statements contain literal values or comments; upgrade the rails-observe gem \(ADR 0012\)/, out)
  end

  def test_a_trace_without_a_release_is_flagged
    status, out, = doctor(tempo: tempo_handler(trace: without_resource_attribute(masked_trace, "service.version")))

    assert_equal 0, status
    assert_match(/warn  +release tag +spans have no service.version/, out)
  end

  def test_an_app_that_does_not_report_a_contract_version_is_flagged
    _, out, = doctor(tempo: tempo_handler(trace: without_resource_attribute(masked_trace, "rails_observe.contract_version")))

    assert_match(/warn  +contract version +not reported/, out)
  end

  def test_an_app_on_a_different_contract_version_is_flagged
    newer = masked_trace.sub('"intValue":"1"', '"intValue":"2"')

    _, out, = doctor(tempo: tempo_handler(trace: newer))

    assert_match(/warn  +contract version +the app reports version 2; this toolkit reads version 1/, out)
  end

  def test_a_backend_that_is_not_configured_is_skipped_with_its_dependent_checks
    status, out, = doctor(tempo: nil)

    assert_equal 0, status
    assert_match(/skip  +tempo +not configured/, out)
    assert_match(/skip  +traces +tempo is unconfigured/, out)
  end

  def test_json_output_has_every_check_and_an_overall_verdict
    status, out, = doctor("--json", stop: [ :prometheus ])
    parsed = JSON.parse(out)

    assert_equal 1, status
    assert_equal false, parsed["healthy"]
    assert_equal "fail", parsed["checks"].find { |check| check["name"] == "prometheus" }["status"]
    assert_equal "doctor", parsed["command"]
  end

  def test_without_a_source_root_the_checkout_check_is_skipped_and_says_what_explain_will_lack
    _, out, = doctor

    assert_match(/skip  +source checkout +source_root is not set; explain will show no code or blame/, out)
  end

  def test_a_source_root_that_is_a_git_repository_is_ok_and_shows_its_commit
    Dir.mktmpdir do |repo|
      system("git", "-C", repo, "init", "-q")
      File.write(File.join(repo, "a.rb"), "x\n")
      system("git", "-C", repo, "add", ".")
      system("git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "-m", "init", out: File::NULL)

      status, out, = doctor(settings: "source_root: #{repo}\n")

      assert_equal 0, status
      assert_match(/ok  +source checkout +git repository at \h{12}/, out)
    end
  end

  def test_a_source_root_that_is_not_a_repository_or_has_no_commits_warns
    Dir.mktmpdir do |plain|
      _, out, = doctor(settings: "source_root: #{plain}\n")
      assert_match(/warn  +source checkout +.* is not a git repository; code is shown but blame and history are not/, out)

      system("git", "-C", plain, "init", "-q")
      _, out, = doctor(settings: "source_root: #{plain}\n")
      assert_match(/warn  +source checkout +.* has no commits yet/, out)
    end
  end

  def test_a_source_root_that_does_not_exist_fails
    status, out, = doctor(settings: "source_root: /nonexistent/checkout\n")

    assert_equal 1, status
    assert_match(/FAIL  +source checkout +source_root \/nonexistent\/checkout is not a directory/, out)
  end

  def test_doctor_only_reads
    seen = []
    tempo = lambda do |request|
      seen << [ request.verb, request.path ]
      tempo_handler.call(request)
    end

    doctor(tempo: tempo)

    assert(seen.all? { |verb, _| verb == "GET" })
    assert_includes seen.map(&:last), "/api/search"
  end
end
