require "test_helper"

# The Loki adapter against the example stack's real Loki, fed by Alloy from the app's log/events.jsonl. Skipped without LOKI_URL, and
# tests that need traffic or an exception skip with a message saying what to run.
class LiveLokiTest < Minitest::Test
  def setup
    url = ENV["LOKI_URL"]
    skip "set LOKI_URL to run the Loki integration tests" unless url

    @client = Toolkit::Loki::Client.build(url: url)
    @logs = Toolkit::Adapters::Loki.new(@client)
    @window = Transport::TimeWindow.last(6 * 3600)
  end

  def test_loki_is_ready
    assert @client.ready?
  end

  def test_the_shipper_sets_the_labels_the_adapter_filters_on
    labels = @client.labels(window: @window).dig("data")

    %w[service release event].each { |label| assert_includes labels, label }
  end

  def test_recent_events_come_back_as_log_events_with_their_fields
    events = @logs.search_logs(window: @window, service: "ecommerce", limit: 20)
    skip "no events in the last 6 hours; run bin/traffic in the example app" if events.empty?

    assert(events.all? { |event| event.is_a?(Toolkit::LogEvent) && event.service == "ecommerce" && event.event })
    assert_equal events.map(&:time).sort.reverse, events.map(&:time), "newest first"
  end

  def test_one_requests_events_can_be_found_by_its_trace_id
    sample = @logs.search_logs(window: @window, service: "ecommerce", event: "action_controller.request_completed", limit: 20).find(&:trace_id)
    skip "no request events with a trace id; run bin/traffic in the example app" unless sample

    events = @logs.search_logs(window: @window, service: "ecommerce", trace_id: sample.trace_id, limit: 50)

    assert_includes events.map(&:event), "action_controller.request_completed"
    assert_equal [ sample.trace_id ], events.map(&:trace_id).uniq
  end

  def test_a_value_with_quotes_and_braces_is_searched_literally_and_finds_nothing
    assert_empty @logs.search_logs(window: @window, service: %(ecommerce"} or {job=~".+), limit: 5)
  end

  def test_a_syntax_error_from_loki_is_a_rejected_query_not_a_crash
    assert_raises(Toolkit::QueryRejected) { @client.query_range(query: "this is not logql", window: @window, limit: 1) }
  end

  def test_an_exception_reported_by_the_app_is_explained_from_the_logs
    events = @logs.search_logs(window: @window, service: "ecommerce", event: "exception.reported", limit: 20)
    skip "no exception.reported events; run `bin/faults on coupon_crash` and bin/traffic in the example app" if events.empty?

    report = Toolkit::Analyzers::ExplainExceptions.new(logs: @logs).for_logs(window: @window, service: "ecommerce")

    assert_equal events.first.attributes["exception_class"], report.findings.first.data[:exception_class]
    assert report.findings.first.evidence.first.query
  end
end
