require "test_helper"

class InvestigationLedgerTest < Minitest::Test
  Investigation = RailsObserve::Toolkit::Investigation
  Memory = RailsObserve::Toolkit::Memory

  def finding(claim, kind: "slow_endpoint", data: {}, evidence: [ { backend: "prometheus", operation: "latency", filters: { endpoint: "POST /orders" }, query: "up", url: nil } ])
    { analyzer: "slowest_endpoints", kind: kind, claim: claim, data: data, evidence: evidence }
  end

  def recall(id, status: "confirmed", cause: "N+1")
    incident = Memory::Incident.new(id: id, service: "shop", question: "q", endpoint: "POST /orders", release: "v1", signatures: [], summary: "slow orders", diagnosis: {}, status: status,
      cause: cause, resolution: nil, created_at: "2026-12-01T00:00:00Z", updated_at: "2026-12-01T00:00:00Z")
    Memory::Recall.new(incident: incident, reason: "same endpoint (POST /orders)")
  end

  def test_gives_every_finding_an_id_and_returns_the_result_with_the_ids
    ledger = Investigation::Ledger.new

    result = ledger.add_result("slowest_endpoints", { findings: [ finding("A is slow"), finding("B is slow") ], limits: [ "few samples" ] })

    assert_equal %w[F1 F2], result[:findings].map { |item| item[:id] }
    assert_equal %w[F1 F2], ledger.entries.map(&:id)
    assert_equal [ "few samples" ], ledger.limits
    assert_equal "A is slow", ledger.find("F1").claim
  end

  def test_ids_keep_counting_across_tool_calls
    ledger = Investigation::Ledger.new
    ledger.add_result("slowest_endpoints", { findings: [ finding("A") ], limits: [] })
    result = ledger.add_result("explain_exceptions", { findings: [ finding("B", kind: "exception") ], limits: [] })

    assert_equal "F2", result[:findings].first[:id]
    assert ledger.known?("F2")
    refute ledger.known?("F3")
  end

  def test_a_list_of_releases_becomes_one_citable_entry
    ledger = Investigation::Ledger.new
    releases = [ { release: "v1", first_seen_at: "2026-12-10T10:00:00Z", query: "q1" }, { release: "v2", first_seen_at: "2026-12-10T11:00:00Z", query: "q1" } ]

    result = ledger.add_result("list_releases", releases)

    assert_equal %w[R1 R1], result.map { |release| release[:id] }
    assert_includes ledger.find("R1").claim, "v1 (first seen 2026-12-10T10:00:00Z), v2"
    assert_equal 1, ledger.find("R1").evidence.size
  end

  def test_an_empty_release_list_or_a_result_without_findings_adds_nothing
    ledger = Investigation::Ledger.new

    assert_equal [], ledger.add_result("list_releases", [])
    assert_equal({ truncated: true }, ledger.add_result("slowest_endpoints", { truncated: true }))
    assert_empty ledger.entries
    assert_predicate ledger, :empty?
  end

  def test_earlier_incidents_are_citable_but_do_not_count_as_evidence_gathered
    ledger = Investigation::Ledger.new

    id = ledger.add_incident(recall(7))

    assert_equal "I7", id
    assert ledger.known?("I7")
    assert_predicate ledger, :empty?
    assert_includes ledger.find("I7").claim, "confirmed"
    assert_includes ledger.find("I7").claim, "confirmed cause: N+1"
  end

  def test_adding_the_same_incident_twice_keeps_one_entry
    ledger = Investigation::Ledger.new
    2.times { ledger.add_incident(recall(7)) }

    assert_equal 1, ledger.entries.size
  end

  def test_queries_are_the_unique_evidence_of_all_entries
    ledger = Investigation::Ledger.new
    ledger.add_result("slowest_endpoints", { findings: [ finding("A"), finding("B") ], limits: [] })

    assert_equal [ { backend: "prometheus", operation: "latency", filters: { endpoint: "POST /orders" }, query: "up", url: nil } ], ledger.queries
  end

  def test_limits_are_not_repeated
    ledger = Investigation::Ledger.new
    ledger.add_limits([ "a", "b" ])
    ledger.add_limits([ "b", "c" ])

    assert_equal %w[a b c], ledger.limits
  end

  def test_the_text_for_the_model_lists_the_ids_the_claims_and_the_limits
    ledger = Investigation::Ledger.new
    ledger.add_result("slowest_endpoints", { findings: [ finding("A is slow", data: { typical_ms: 400 }) ], limits: [ "few samples" ] })

    text = ledger.to_model_text

    assert_includes text, "[F1] (slow_endpoint) A is slow"
    assert_includes text, %("typical_ms":400)
    assert_includes text, "- few samples"
  end

  def test_the_model_text_says_so_when_there_is_nothing
    text = Investigation::Ledger.new.to_model_text

    assert_includes text, "(none)"
    assert_includes text, "(nothing was reported)"
  end
end
