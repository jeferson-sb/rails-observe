module RailsObserve
  module Evals
    # What a diagnosis run produced for one scenario: the first investigation, and (only where a catalog entry asks for it)
    # a second one made after a person's confirmation of the first, to see whether memory recognises the repeat.
    DiagnosisOutcome = Data.define(:diagnosis, :repeat)

    # Judges what the model concluded by the evidence it cited, not by its wording: a hypothesis is only as good as the
    # findings it points at, and those are the analyzers' words. `inconclusive` is for when no verdict is possible.
    module DiagnosisExpectations
      CONFIDENT = %w[high medium].freeze

      class Base
        def call(outcome, scenario:)
          verdict = judge(outcome)
          Result.new(scenario: scenario, check: description, status: verdict[:status], detail: verdict[:detail], claims: claims(outcome.diagnosis))
        end

        private
          def pass(detail = "ok") = { status: :pass, detail: detail }

          def fail_with(detail) = { status: :fail, detail: detail }

          def inconclusive(detail) = { status: :inconclusive, detail: detail }

          def lead(diagnosis)
            diagnosis.hypotheses.find { |hypothesis| !hypothesis.guess }
          end

          def cited(diagnosis, hypothesis)
            hypothesis.supporting.filter_map { |id| diagnosis.evidence.find { |entry| entry.id == id } }
          end

          # What a reader needs to see why it failed: the hypotheses, and what each one cited.
          def claims(diagnosis)
            diagnosis.hypotheses.map { |hypothesis| "[#{hypothesis.guess ? 'guess' : hypothesis.confidence}] #{hypothesis.title} (cites #{hypothesis.supporting.join(', ').then { |ids| ids.empty? ? 'nothing' : ids }})" }
          end
      end

      # The leading hypothesis (the first that is not a guess) must be at least medium confidence and must cite a finding
      # whose claim matches `pattern`, the finding an analyzer produces for the seeded fault.
      class LeadCites < Base
        def initialize(pattern:, names:)
          @pattern = pattern
          @names = names
        end

        def description
          "diagnosis: the leading hypothesis cites the finding that shows #{@names}"
        end

        private
          def judge(outcome)
            diagnosis = outcome.diagnosis
            hypothesis = lead(diagnosis)
            return fail_with("no hypothesis cites any evidence (#{diagnosis.hypotheses.size} hypothesis(es), #{diagnosis.evidence.size} piece(s) of evidence gathered)") unless hypothesis
            return fail_with("the leading hypothesis #{hypothesis.title.inspect} has only low confidence") unless CONFIDENT.include?(hypothesis.confidence)

            hit = cited(diagnosis, hypothesis).find { |entry| entry.claim.match?(@pattern) }
            return pass("cites #{hit.id}: #{hit.claim[0, 100]}") if hit

            fail_with("the leading hypothesis #{hypothesis.title.inspect} cites #{hypothesis.supporting.join(', ')}, none of which shows #{@names}")
          end
      end

      # On a healthy release the right answer is "nothing is wrong": no hypothesis may be offered with medium or high confidence.
      class NothingConfident < Base
        def description
          "diagnosis: a healthy release is not blamed (no confident hypothesis)"
        end

        private
          def judge(outcome)
            diagnosis = outcome.diagnosis
            return inconclusive("no evidence was gathered, so this says nothing about the model") if diagnosis.evidence.empty?

            confident = diagnosis.hypotheses.reject(&:guess).select { |hypothesis| CONFIDENT.include?(hypothesis.confidence) }
            return pass if confident.empty?

            fail_with("blamed a healthy release: #{confident.map { |hypothesis| "#{hypothesis.title.inspect} (#{hypothesis.confidence})" }.join('; ')}")
          end
      end

      # After a person confirms the first diagnosis, investigating the same fault again must bring it back from memory, as a
      # confirmed incident, before the model sees the evidence.
      class RecallsEarlier < Base
        def description
          "memory: a repeat of a confirmed incident is recalled"
        end

        private
          def judge(outcome)
            first = outcome.diagnosis
            return inconclusive("the first investigation did not reach a hypothesis, so nothing was remembered") unless first.incident_id
            return inconclusive("the repeat investigation did not run") unless outcome.repeat

            match = outcome.repeat.recalled.find { |recalled| recalled[:id] == first.incident_id }
            return fail_with("the repeat did not recall incident #{first.incident_id}; it recalled #{outcome.repeat.recalled.map { |recalled| recalled[:id] }.inspect}") unless match
            return fail_with("incident #{first.incident_id} was recalled as #{match[:status]}, not confirmed") unless match[:status] == "confirmed"

            pass("recalled incident #{first.incident_id}: #{match[:reason]}")
          end
      end
    end
  end
end
