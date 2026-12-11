module RailsObserve
  module Toolkit
    module Investigation
      # One citable item: a finding a tool returned, a list of releases, or an earlier incident. The model may
      # cite `id` and nothing else (ADR 0018).
      Entry = Data.define(:id, :kind, :source, :claim, :data, :evidence) do
        def to_h
          { id: id, kind: kind, source: source, claim: claim, data: data, evidence: evidence }
        end
      end

      # Everything an investigation learned, numbered so the model can cite it and the checks can verify the citations.
      # Findings are `F1`, `F2`, ...; releases `R1`, ...; earlier incidents `I<incident id>`.
      class Ledger
        attr_reader :limits

        def initialize
          @entries = []
          @limits = []
          @counters = Hash.new(0)
        end

        def entries
          @entries.dup
        end

        def empty?
          @entries.none? { |entry| entry.id.start_with?("F", "R") }
        end

        def known?(id)
          @entries.any? { |entry| entry.id == id }
        end

        def find(id)
          @entries.find { |entry| entry.id == id }
        end

        # Records what a tool returned. `result` is the `result` of its envelope: a report (findings and limits) or a
        # list of releases. Returns the same structure with an `id` added to each finding, for the model to read.
        def add_result(tool, result)
          return add_releases(tool, result) if result.is_a?(Array)
          return result unless result.is_a?(Hash) && result[:findings].is_a?(Array)

          findings = result[:findings].map { |finding| finding.merge(id: add_finding(tool, finding)) }
          add_limits(result[:limits])
          result.merge(findings: findings)
        end

        def add_incident(recall)
          incident = recall.incident
          id = "I#{incident.id}"
          return id if known?(id)

          detail = [ incident.cause && "confirmed cause: #{incident.cause}", incident.resolution && "resolution: #{incident.resolution}" ].compact.join("; ")
          claim = "An earlier investigation (#{recall.reason}) was #{incident.status}: #{incident.summary}#{detail.empty? ? '' : " (#{detail})"}."
          @entries << Entry.new(id: id, kind: "past_incident", source: "incident_memory", claim: claim, data: { status: incident.status, release: incident.release, recorded_at: incident.created_at }.compact, evidence: [])
          id
        end

        def add_limits(notes)
          Array(notes).each { |note| @limits << note unless @limits.include?(note) }
        end

        # The queries behind the findings, without repeats: what a person would run to check them.
        def queries
          @entries.flat_map(&:evidence).uniq.map { |evidence| evidence.slice(:backend, :operation, :filters, :query, :url) }
        end

        # What the model is shown when it must conclude: only the ledger, nothing it could not cite.
        def to_model_text
          lines = @entries.map { |entry| "[#{entry.id}] (#{entry.kind}) #{entry.claim}\n    data: #{JSON.generate(entry.data)}" }
          limits = @limits.map { |note| "- #{note}" }
          [ "EVIDENCE (cite these ids)", lines.empty? ? "(none)" : lines.join("\n"), "", "WHAT COULD NOT BE CHECKED", limits.empty? ? "(nothing was reported)" : limits.join("\n") ].join("\n")
        end

        private
          def add_finding(tool, finding)
            id = next_id("F")
            @entries << Entry.new(id: id, kind: finding[:kind].to_s, source: tool, claim: finding[:claim].to_s, data: finding[:data] || {}, evidence: Array(finding[:evidence]))
            id
          end

          def add_releases(tool, releases)
            return releases if releases.empty?

            id = next_id("R")
            names = releases.map { |release| "#{release[:release]} (first seen #{release[:first_seen_at]})" }.join(", ")
            queries = releases.filter_map { |release| release[:query] }.uniq.map { |query| { backend: "prometheus", operation: "list_deploys", filters: {}, query: query, url: nil } }
            @entries << Entry.new(id: id, kind: "release_list", source: tool, claim: "Releases that served requests in the window, oldest first: #{names}.", data: { releases: releases.map { |release| release[:release] } }, evidence: queries)
            releases.map { |release| release.merge(id: id) }
          end

          def next_id(prefix)
            "#{prefix}#{@counters[prefix] += 1}"
          end
      end
    end
  end
end
