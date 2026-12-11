module RailsObserve
  module Toolkit
    module Cli
      # Turns reports into text for people and JSON for programs. Both carry the same facts, including what
      # could not be checked.
      module Formatter
        def self.time(value)
          value.utc.strftime("%Y-%m-%d %H:%M:%SZ")
        end

        def self.header(command, window, service)
          scope = service ? "service #{service}  " : ""
          "#{command}  #{scope}#{time(window.from)} to #{time(window.to)}"
        end

        def self.report(report, command:, window:, service:, evidence: false)
          lines = [ header(command, window, service), "" ]
          lines << "No findings." if report.findings.empty?
          report.findings.each_with_index do |finding, index|
            lines << "#{index + 1}. [#{finding.kind}] #{finding.claim}"
            lines.concat(exception_details(finding)) if finding.kind == :exception
            lines.concat(evidence_lines(finding)) if evidence
          end
          lines.concat([ "", "Limits (what this could not check):", *report.limits.map { |limit| "  - #{limit}" } ]) if report.limits.any?
          lines.join("\n")
        end

        def self.deploys(deploys, window:, service:)
          lines = [ header("deploys", window, service), "" ]
          return (lines << "No releases served requests in this window.").join("\n") if deploys.empty?

          width = deploys.map { |deploy| deploy.release.length }.max
          deploys.each do |deploy|
            note = deploy.before_window ? "  (already running when the window began; start is earlier)" : ""
            lines << "#{deploy.release.ljust(width)}  first seen #{time(deploy.first_seen_at)}  (to within #{deploy.resolution_seconds}s)#{note}"
          end
          lines.join("\n")
        end

        # A diagnosis for a person: the hypotheses in order, each beside the evidence it cites, then what was recalled,
        # what could not be checked, and what it cost.
        def self.diagnosis(diagnosis, window:, evidence: false)
          lines = [ header("investigate", window, diagnosis.service), "", "Question: #{diagnosis.question}", "", "Summary: #{diagnosis.summary}" ]
          lines << "" << "No hypothesis is supported by the evidence." if diagnosis.hypotheses.empty?
          diagnosis.hypotheses.each_with_index { |hypothesis, index| lines.concat(hypothesis_lines(hypothesis, index + 1, diagnosis.evidence)) }
          lines.concat(recalled_lines(diagnosis.recalled))
          lines.concat([ "", "Queries run (what to repeat to check this):", *diagnosis.queries.map { |query| "  - #{query_line(query)}" } ]) if evidence && diagnosis.queries.any?
          lines.concat([ "", "Limits (what this could not check):", *diagnosis.limits.map { |limit| "  - #{limit}" } ]) if diagnosis.limits.any?
          lines << "" << usage_line(diagnosis)
          lines.join("\n")
        end

        def self.hypothesis_lines(hypothesis, number, entries)
          lines = [ "", "#{number}. [#{hypothesis.guess ? 'guess' : hypothesis.confidence}] #{hypothesis.title}", "   #{hypothesis.explanation}" ]
          lines << "   (cites no evidence: this is a guess)" if hypothesis.guess
          cited(hypothesis.supporting, entries).each { |entry| lines << "   supports  #{entry.id}: #{entry.claim}" }
          cited(hypothesis.contradicting, entries).each { |entry| lines << "   against   #{entry.id}: #{entry.claim}" }
          lines << "   to confirm: #{hypothesis.what_would_confirm}" unless hypothesis.what_would_confirm.empty?
          lines.concat([ "   suggested (not run by this tool):", *hypothesis.suggested_actions.map { |action| "     - #{action}" } ]) if hypothesis.suggested_actions.any?
          lines
        end

        def self.cited(ids, entries)
          ids.filter_map { |id| entries.find { |entry| entry.id == id } }
        end

        def self.recalled_lines(recalled)
          return [] if recalled.empty?

          [ "", "Remembered from earlier investigations (hints, not facts about now):", *recalled.map { |match| "  - I#{match[:id]} [#{match[:status]}] #{match[:summary]}#{match[:cause] ? " (cause: #{match[:cause]})" : ''}  — #{match[:reason]}" } ]
        end

        def self.query_line(query)
          [ query[:backend], query[:operation], query[:query] || query[:filters].to_a.map { |key, value| "#{key}=#{value}" }.join(" ") ].compact.join("  ")
        end

        def self.usage_line(diagnosis)
          usage = diagnosis.usage
          tokens = "Used #{usage.total} tokens (#{usage.input_tokens} in, #{usage.output_tokens} out)."
          return tokens unless diagnosis.incident_id

          "#{tokens} Remembered as incident #{diagnosis.incident_id}: tell it whether this was right with `rails-observe feedback #{diagnosis.incident_id} confirm|reject --cause \"...\"`."
        end

        def self.incidents(incidents)
          return "The memory holds no incidents yet." if incidents.empty?

          incidents.map { |incident| "#{incident.id.to_s.rjust(4)}  #{incident.created_at}  #{incident.status.ljust(9)}  #{incident.service}  #{incident.summary.to_s.lines.first.to_s.strip[0, 90]}" }.join("\n")
        end

        def self.incident(incident)
          lines = [ "Incident #{incident.id}  #{incident.status}  #{incident.service}  #{incident.created_at}", "", "Question: #{incident.question}" ]
          lines << "Endpoint: #{incident.endpoint}" if incident.endpoint
          lines << "Release: #{incident.release}" if incident.release
          lines << "Summary: #{incident.summary}"
          lines << "Cause (confirmed by a person): #{incident.cause}" if incident.cause
          lines << "Resolution: #{incident.resolution}" if incident.resolution
          lines << "Matches on: #{incident.signatures.join(', ')}" if incident.signatures.any?
          lines.join("\n")
        end

        def self.json(command:, window:, service:, result:)
          JSON.pretty_generate(
            command: command, service: service,
            window: { from: window.from.utc.iso8601, to: window.to.utc.iso8601 },
            result: result
          )
        end

        def self.deploy_hash(deploy)
          {
            service: deploy.service, release: deploy.release, first_seen_at: deploy.first_seen_at.utc.iso8601,
            before_window: deploy.before_window, resolution_seconds: deploy.resolution_seconds, query: deploy.query
          }
        end

        # The part of an exception finding a person reads first: where it started, the code, who changed it.
        def self.exception_details(finding)
          data = finding.data
          lines = []
          lines << "     call path: #{data[:call_path].join('  <-  ')}" if data[:call_path]&.any?
          lines.concat(code_lines(data[:code])) if data[:code]
          lines << "     last changed: #{data[:blame][:author]} on #{data[:blame][:date]&.slice(0, 10)} in #{data[:blame][:commit]}: #{data[:blame][:subject].inspect}" if data.dig(:blame, :committed)
          lines << "     last changed: not committed yet (a local change)" if data[:blame] && !data[:blame][:committed]
          if data[:recent_changes]&.any?
            lines << "     recent changes to #{data.dig(:top_frame, :path)}:"
            data[:recent_changes].each { |change| lines << "       #{change[:commit]}  #{change[:date].slice(0, 10)}  #{change[:author]}  #{change[:subject]}" }
          end
          lines
        end
        private_class_method :exception_details

        def self.code_lines(code)
          width = code[:lines].map { |line| line[:number].to_s.length }.max
          header = "     code (#{code[:path]}, read from #{code[:at]}):"
          header_and_lines = code[:lines].map { |line| "       #{line[:highlight] ? '>' : ' '} #{line[:number].to_s.rjust(width)} | #{line[:text]}" }
          [ header, *header_and_lines ]
        end
        private_class_method :code_lines

        def self.evidence_lines(finding)
          finding.evidence.map do |item|
            filters = item.filters.map { |key, value| "#{key}=#{value}" }.join(" ")
            parts = [ "evidence: #{item.backend} #{item.operation}", (filters.empty? ? nil : "(#{filters})"), item.query && "- #{item.query}", item.url && "- #{item.url}" ]
            "     #{parts.compact.join(' ')}"
          end
        end
        private_class_method :evidence_lines
      end
    end
  end
end
