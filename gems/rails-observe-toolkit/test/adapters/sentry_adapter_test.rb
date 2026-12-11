require "test_helper"

# The Sentry adapter on payloads shaped like Sentry's documented API responses (issues list, issue event with an exception entry).
class SentryAdapterTest < Minitest::Test
  Adapter = RailsObserve::Toolkit::Adapters::Sentry

  class FakeClient
    attr_reader :calls

    def initialize(issues: [], event: {})
      @issues = issues
      @event = event
      @calls = []
    end

    def issues(**arguments)
      @calls << [ :issues, arguments ]
      @issues
    end

    def issue(id)
      @calls << [ :issue, id ]
      @issues.first
    end

    def event(issue_id, event_id: "latest")
      @calls << [ :event, issue_id, event_id ]
      @event
    end
  end

  def raw_issue(**overrides)
    {
      "id" => "1234", "shortId" => "SHOP-1", "title" => "NoMethodError: undefined method 'percent_off' for nil", "culprit" => "PlaceOrder#discount_percent",
      "permalink" => "https://sentry.io/organizations/acme/issues/1234/", "level" => "error", "status" => "unresolved", "platform" => "ruby",
      "count" => "214", "userCount" => 31, "firstSeen" => "2026-12-10T10:00:00.000000Z", "lastSeen" => "2026-12-10T11:59:00.000000Z",
      "project" => { "id" => "7", "name" => "Shop", "slug" => "shop" }
    }.merge(overrides)
  end

  # Frames oldest first, the one that raised last, as Sentry lists them.
  def raw_event(**overrides)
    {
      "eventID" => "b" * 32, "groupID" => "1234", "dateCreated" => "2026-12-10T11:59:00.123456Z", "release" => { "version" => "v2" },
      "tags" => [ { "key" => "environment", "value" => "production" }, { "key" => "level", "value" => "error" } ],
      "contexts" => { "trace" => { "trace_id" => "c" * 32, "span_id" => "d" * 16 } },
      "entries" => [
        { "type" => "breadcrumbs", "data" => { "values" => [] } },
        { "type" => "exception", "data" => { "values" => [
          { "type" => "KeyError", "value" => "the cause", "mechanism" => { "type" => "generic", "handled" => true }, "stacktrace" => { "frames" => [ { "filename" => "cause.rb", "lineNo" => 1, "inApp" => true } ] } },
          { "type" => "NoMethodError", "value" => "undefined method 'percent_off' for nil", "mechanism" => { "type" => "rack", "handled" => false }, "stacktrace" => { "frames" => [
            { "filename" => "gems/rack-3.0/lib/rack.rb", "absPath" => "/usr/local/bundle/gems/rack-3.0/lib/rack.rb", "function" => "call", "lineNo" => 10, "inApp" => false },
            { "filename" => "app/controllers/orders_controller.rb", "absPath" => "/rails/app/controllers/orders_controller.rb", "function" => "create", "module" => "OrdersController", "lineNo" => 23, "inApp" => true },
            { "filename" => "app/services/place_order.rb", "absPath" => "/rails/app/services/place_order.rb", "function" => "discount_percent", "lineNo" => 43, "inApp" => true }
          ] } }
        ] } }
      ]
    }.merge(overrides)
  end

  def build(**data)
    client = FakeClient.new(**data)
    [ Adapter.new(client, project: "shop"), client ]
  end

  def test_declares_only_the_errors_capability
    adapter, = build

    assert_equal [ :errors ], Adapter.capabilities
    assert_raises(Toolkit::Unsupported) { adapter.search_traces(window: window) }
    assert_raises(Toolkit::Unsupported) { adapter.search_logs(window: window, service: "shop") }
  end

  def test_turns_sentry_issues_into_issue_objects
    adapter, = build(issues: [ raw_issue ])

    issue = only(adapter.list_issues(window: window))

    assert_equal [ "1234", "SHOP-1", "ruby", 214, 31, "shop" ], [ issue.id, issue.short_id, issue.platform, issue.event_count, issue.user_count, issue.project ]
    assert_equal Time.utc(2026, 12, 10, 10, 0, 0), issue.first_seen
    assert_equal "https://sentry.io/organizations/acme/issues/1234/", issue.url
    assert_equal "is:unresolved", issue.query
  end

  def test_the_search_is_unresolved_issues_narrowed_by_a_release_and_the_project_comes_from_the_settings
    adapter, client = build(issues: [])

    adapter.list_issues(window: window, release: "v2", environment: "production", limit: 5)

    _, arguments = client.calls.first
    assert_equal [ "is:unresolved release:v2", "shop", "production", 5 ], [ arguments[:query], arguments[:project], arguments[:environment], arguments[:limit] ]
  end

  def test_a_value_cannot_add_a_term_to_the_search
    adapter, client = build

    [ "v1 OR is:resolved", "v1\" is:ignored", "a b", "x\ny" ].each do |hostile|
      assert_raises(Toolkit::InvalidQuery, hostile.inspect) { adapter.list_issues(window: window, release: hostile) }
      assert_raises(Toolkit::InvalidQuery, hostile.inspect) { adapter.list_issues(window: window, environment: hostile) }
    end
    assert_empty client.calls
  end

  def test_an_event_has_the_exception_that_was_raised_with_frames_newest_first
    adapter, = build(event: raw_event)

    event = adapter.get_event(issue_id: 1234)

    assert_equal [ "NoMethodError", "undefined method 'percent_off' for nil", "v2", "production", "c" * 32, false ], [ event.exception_class, event.message, event.release, event.environment, event.trace_id, event.handled ]
    assert_equal [ "app/services/place_order.rb", "app/controllers/orders_controller.rb", "gems/rack-3.0/lib/rack.rb" ], event.frames.map { |frame| frame[:path] }
    assert_equal [ true, true, false ], event.frames.map { |frame| frame[:in_app] }
    assert_equal [ 43, 23, 10 ], event.frames.map { |frame| frame[:line] }
    assert_equal "discount_percent", event.frames.first[:label]
    assert_equal Time.utc(2026, 12, 10, 11, 59, 0, 123_456), event.time
  end

  def test_in_a_chain_the_last_exception_is_the_one_that_was_raised_not_its_cause
    adapter, = build(event: raw_event)

    assert_equal "NoMethodError", adapter.get_event(issue_id: 1).exception_class
  end

  def test_an_event_without_an_exception_entry_has_no_frames
    adapter, = build(event: raw_event("entries" => [ { "type" => "message", "data" => { "formatted" => "hello" } } ], "message" => "hello"))

    event = adapter.get_event(issue_id: 1)

    assert_equal [ [], "hello" ], [ event.frames, event.message ]
  end

  def test_a_release_that_is_a_plain_string_or_missing_is_handled
    adapter, = build(event: raw_event("release" => "v9"))
    assert_equal "v9", adapter.get_event(issue_id: 1).release

    adapter, = build(event: raw_event("release" => nil))
    assert_nil adapter.get_event(issue_id: 1).release
  end

  def test_a_very_long_message_is_cut
    adapter, = build(event: raw_event("entries" => [ { "type" => "exception", "data" => { "values" => [ { "type" => "E", "value" => "x" * 5000, "stacktrace" => { "frames" => [] } } ] } } ]))

    assert_equal 1_000, adapter.get_event(issue_id: 1).message.length
  end

  def test_get_issue_returns_one_issue
    adapter, client = build(issues: [ raw_issue ])

    assert_equal "1234", adapter.get_issue(1234).id
    assert_equal [ :issue, 1234 ], client.calls.first
  end
end
