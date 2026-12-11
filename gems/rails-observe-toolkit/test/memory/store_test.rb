require "test_helper"
require "sqlite3"

class MemoryStoreTest < Minitest::Test
  Memory = RailsObserve::Toolkit::Memory
  Policy = RailsObserve::Toolkit::Redaction::Policy
  NOW = Time.utc(2026, 12, 10, 12, 0, 0)

  def with_store(now: -> { NOW })
    Dir.mktmpdir do |dir|
      path = File.join(dir, "nested", "memory.sqlite3")
      store = Memory::Store.open(path: path, policy: Policy.new, now: now)
      yield store, path
      store.close
    end
  end

  def record(store, **overrides)
    store.record(**{ service: "shop", question: "why is checkout slow?", summary: "N+1 in orders", diagnosis: { hypotheses: [] }, endpoint: "POST /orders", release: "v1", signatures: [ "exception:abc" ] }.merge(overrides))
  end

  def test_records_an_incident_as_proposed_and_reads_it_back
    with_store do |store|
      incident = record(store, diagnosis: { hypotheses: [ { title: "N+1", cites: [ "F1" ] } ] })

      found = store.find(incident.id)

      assert_equal [ "proposed", "shop", "POST /orders", "v1", [ "exception:abc" ] ], [ found.status, found.service, found.endpoint, found.release, found.signatures ]
      assert_equal "2026-12-10T12:00:00Z", found.created_at
      assert_equal [ { title: "N+1", cites: [ "F1" ] } ], found.diagnosis[:hypotheses]
    end
  end

  def test_everything_stored_is_redacted_first
    with_store do |store|
      incident = record(store, question: "why did ana@example.com fail?", summary: "token=abc123 was rejected", diagnosis: { note: "retry with password=hunter2", api_token: "x" })

      stored = store.find(incident.id)

      assert_equal "why did [email] fail?", stored.question
      assert_equal "token=[redacted] was rejected", stored.summary
      assert_equal({ note: "retry with password=[redacted]", api_token: "[redacted]" }, stored.diagnosis)
    end
  end

  def test_feedback_text_is_redacted_too
    with_store do |store|
      incident = record(store)

      updated = store.give_feedback(incident.id, verdict: "confirmed", cause: "api_key=abc in config for ana@example.com", resolution: "rotated, PR 12")

      assert_equal [ "confirmed", "api_key=[redacted] in config for [email]", "rotated, PR 12" ], [ updated.status, updated.cause, updated.resolution ]
    end
  end

  def test_text_that_looks_like_sql_is_stored_as_text
    with_store do |store|
      hostile = "x'); DROP TABLE incidents; --"
      incident = record(store, question: hostile, signatures: [ hostile ], endpoint: hostile)

      assert_equal hostile, store.find(incident.id).question
      assert_equal 1, store.recent.size
      assert_equal 1, store.recall(service: "shop", signatures: [ hostile ]).size
    end
  end

  def test_the_file_is_private_and_its_folder_is_created
    with_store do |store, path|
      record(store)

      assert File.file?(path)
      assert_equal "600", format("%o", File.stat(path).mode & 0o777)
    end
  end

  def test_find_returns_nil_for_an_unknown_or_malformed_id
    with_store do |store|
      assert_nil store.find(999)
      assert_nil store.find("abc")
      assert_nil store.find(nil)
    end
  end

  def test_feedback_on_an_unknown_incident_returns_nil_and_a_bad_verdict_is_refused
    with_store do |store|
      incident = record(store)

      assert_nil store.give_feedback(999, verdict: "confirmed")
      assert_raises(ArgumentError) { store.give_feedback(incident.id, verdict: "maybe") }
      assert_equal "proposed", store.find(incident.id).status
    end
  end

  # ---- recall

  def test_recall_finds_an_exact_repeat_by_signature_and_says_why
    with_store do |store|
      earlier = record(store, signatures: [ "exception:abc" ], endpoint: "POST /orders")
      record(store, signatures: [ "exception:zzz" ], endpoint: "GET /products")

      matches = store.recall(service: "shop", signatures: [ "exception:abc" ], endpoint: nil)

      assert_equal [ earlier.id ], matches.map { |match| match.incident.id }
      assert_equal "same signature as this investigation", matches.first.reason
    end
  end

  def test_recall_finds_the_same_endpoint_when_no_signature_matches
    with_store do |store|
      earlier = record(store, signatures: [ "exception:abc" ], endpoint: "POST /orders")

      matches = store.recall(service: "shop", signatures: [ "exception:other" ], endpoint: "POST /orders")

      assert_equal [ earlier.id ], matches.map { |match| match.incident.id }
      assert_equal "same endpoint (POST /orders)", matches.first.reason
    end
  end

  def test_recall_ranks_confirmed_before_proposed_before_rejected_then_exact_before_endpoint
    with_store do |store|
      rejected = record(store, signatures: [ "exception:abc" ])
      store.give_feedback(rejected.id, verdict: "rejected", cause: "not that")
      proposed = record(store, signatures: [ "exception:abc" ])
      by_endpoint = record(store, signatures: [ "exception:other" ], endpoint: "POST /orders")
      store.give_feedback(by_endpoint.id, verdict: "confirmed", cause: "missing index")
      confirmed = record(store, signatures: [ "exception:abc" ])
      store.give_feedback(confirmed.id, verdict: "confirmed", cause: "N+1")

      matches = store.recall(service: "shop", signatures: [ "exception:abc" ], endpoint: "POST /orders")

      assert_equal [ confirmed.id, by_endpoint.id, proposed.id, rejected.id ], matches.map { |match| match.incident.id }
    end
  end

  def test_recall_is_per_service_excludes_the_current_incident_and_is_limited
    with_store do |store|
      record(store, service: "other", signatures: [ "exception:abc" ])
      current = record(store, signatures: [ "exception:abc" ])
      6.times { record(store, signatures: [ "exception:abc" ]) }

      matches = store.recall(service: "shop", signatures: [ "exception:abc" ], exclude_id: current.id)

      assert_equal 5, matches.size
      refute_includes matches.map { |match| match.incident.id }, current.id
      assert(matches.all? { |match| match.incident.service == "shop" })
    end
  end

  def test_recall_with_nothing_to_match_on_finds_nothing
    with_store do |store|
      record(store)

      assert_empty store.recall(service: "shop", signatures: [], endpoint: nil)
    end
  end

  def test_recent_lists_newest_first_and_can_filter_by_service
    with_store do |store|
      first = record(store)
      other = record(store, service: "other")
      third = record(store)

      assert_equal [ third.id, other.id, first.id ], store.recent.map(&:id)
      assert_equal [ third.id, first.id ], store.recent(service: "shop").map(&:id)
    end
  end

  def test_memory_survives_reopening_the_file
    Dir.mktmpdir do |dir|
      path = File.join(dir, "memory.sqlite3")
      first = Memory::Store.open(path: path, policy: Policy.new, now: -> { NOW })
      id = record(first).id
      first.close

      second = Memory::Store.open(path: path, policy: Policy.new, now: -> { NOW })

      assert_equal "N+1 in orders", second.find(id).summary
      second.close
    end
  end

  def test_a_file_from_a_newer_version_is_refused_rather_than_misread
    Dir.mktmpdir do |dir|
      path = File.join(dir, "memory.sqlite3")
      database = SQLite3::Database.new(path)
      database.execute("PRAGMA user_version = 99")
      database.close

      error = assert_raises(Toolkit::Error) { Memory::Store.open(path: path, policy: Policy.new) }

      assert_includes error.message, "newer version"
    end
  end
end
