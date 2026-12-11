module RailsObserve
  module Toolkit
    module Investigation
      # Runs one investigation (ADR 0018): recall what was learned before, let the model gather evidence with the
      # read-only tools, then have it conclude from the numbered evidence alone, check its citations, redact its words,
      # and remember the result. It recommends; it never acts.
      class Investigator
        INCONCLUSIVE = "No findings were gathered, so there is nothing to base a diagnosis on.".freeze

        # llm: anything with #explore and #conclude (see Llm). store: a Memory::Store, or nil to remember nothing.
        def initialize(config:, backends:, now:, llm:, store: nil)
          @config = config
          @settings = config.llm
          @backends = backends
          @now = now
          @llm = llm
          @store = store
          @policy = config.redaction_policy
        end

        # Refuses, before anything is read or sent, a service the settings do not allow findings to be sent for.
        def self.check_allowed!(settings, service)
          raise NotAllowed, "no llm settings: add an `llm:` section to .rails-observe.yml (provider, model, api_key_env, allowed_services)" unless settings
          raise NotAllowed, "service is required (set `service:` in the settings or pass --service)" if service.to_s.empty?
          return if settings.allows?(service)

          raise NotAllowed, "findings for #{service.inspect} may not be sent to a model: it is not in llm.allowed_services (#{settings.allowed_services.join(', ')})"
        end

        def call(question:, window:, service:, endpoint: nil)
          self.class.check_allowed!(@settings, service)
          ledger = Ledger.new
          recalled = recall(service: service, endpoint: endpoint, signatures: [])
          recalled.each { |match| ledger.add_incident(match) }

          exploration = explore(ledger, question: question, service: service, window: window, endpoint: endpoint, recalled: recalled)
          usage = exploration.usage
          return stopped(question, service, ledger, usage, recalled, INCONCLUSIVE) if ledger.empty?
          return stopped(question, service, ledger, usage, recalled, over_budget(usage)) if usage.total > @settings.max_total_tokens

          recalled = add_recalled(ledger, recalled, recall(service: service, endpoint: endpoint, signatures: signatures_of(ledger)))
          conclusion = @llm.conclude(system: Prompts::SYSTEM, prompt: Prompts.conclude(question: question, ledger: ledger), schema: Verifier::SCHEMA)
          diagnosis = Verifier.call(conclusion.text, ledger: ledger, question: question, service: service, usage: usage + conclusion.usage, recalled: recalled.map(&:to_h))
          remember(diagnosis.redact(@policy), ledger, endpoint)
        end

        private
          def explore(ledger, question:, service:, window:, endpoint:, recalled:)
            tools = Tools.new(config: @config, backends: @backends, now: @now, ledger: ledger, max_calls: @settings.max_tool_calls)
            hints = recalled.map { |match| "#{ledger.add_incident(match)} (#{match.incident.status}): #{match.incident.summary}#{match.incident.cause ? " Cause: #{match.incident.cause}." : ''}" }
            task = Prompts.explore(question: question, service: service, window: window, endpoint: endpoint, recalled: hints)
            @llm.explore(system: Prompts::SYSTEM, task: task, tools: tools.model_tools, max_rounds: @settings.max_rounds, max_tool_calls: @settings.max_tool_calls)
          end

          def recall(service:, endpoint:, signatures:)
            return [] unless @store

            @store.recall(service: service, signatures: signatures, endpoint: endpoint)
          end

          def add_recalled(ledger, before, after)
            known = before.map { |match| match.incident.id }
            fresh = after.reject { |match| known.include?(match.incident.id) }
            fresh.each { |match| ledger.add_incident(match) }
            before + fresh
          end

          # What a later investigation can match on: the exception's fingerprint, and the kind of problem at an endpoint.
          def signatures_of(ledger)
            ledger.entries.flat_map do |entry|
              next [] unless entry.id.start_with?("F")

              endpoint = endpoint_of(entry)
              [ entry.kind == "exception" && entry.data[:fingerprint] ? "exception:#{entry.data[:fingerprint]}" : nil, endpoint ? "#{entry.kind}:#{endpoint}" : nil ].compact
            end.uniq
          end

          def endpoint_of(entry)
            entry.data[:endpoint] || entry.evidence.filter_map { |evidence| evidence.dig(:filters, :endpoint) }.first
          end

          def stopped(question, service, ledger, usage, recalled, reason)
            Diagnosis.new(
              question: question, service: service, summary: reason, hypotheses: [], evidence: ledger.entries, queries: ledger.queries,
              limits: ledger.limits, recalled: recalled.map(&:to_h), usage: usage, incident_id: nil
            ).redact(@policy)
          end

          def over_budget(usage)
            "Stopped before concluding: gathering evidence used #{usage.total} tokens, over the budget of #{@settings.max_total_tokens} (llm.max_total_tokens). The evidence found is listed."
          end

          # Only an investigation that reached a hypothesis is worth recalling later.
          def remember(diagnosis, ledger, endpoint)
            return diagnosis unless @store && diagnosis.hypotheses.any?

            lead = diagnosis.hypotheses.first
            cited = lead.supporting.filter_map { |id| ledger.find(id) }
            incident = @store.record(
              service: diagnosis.service, question: diagnosis.question, summary: "#{lead.title}: #{lead.explanation}", diagnosis: diagnosis.to_h,
              endpoint: endpoint || cited.filter_map { |entry| endpoint_of(entry) }.first, signatures: signatures_of(ledger)
            )
            diagnosis.with(incident_id: incident.id)
          end
      end
    end
  end
end
