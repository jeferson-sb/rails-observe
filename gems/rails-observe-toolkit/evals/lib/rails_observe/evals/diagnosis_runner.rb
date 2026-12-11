module RailsObserve
  module Evals
    # Runs `investigate` for every scenario of a recorded run and scores the diagnoses against DiagnosisCatalog.
    #
    # investigate: a callable (question:, window:, service:) returning a Toolkit::Investigation::Diagnosis.
    # confirm: a callable (incident_id) that records a person's confirmation, used only where a repeat is checked.
    #
    # A provider or backend failure makes a scenario inconclusive, not failed: the model was not given a chance. An answer
    # the model produced but that could not be used is the model's failure, and fails.
    #
    # A provider that says it is busy or that a rate limit was hit is waited out and tried again, a couple of times: a free tier
    # allows only a few requests a minute. If it still refuses, the scenario is inconclusive, never a pass.
    class DiagnosisRunner
      TRANSIENT = /RateLimit|ServiceUnavailable|Overloaded|high demand|quota/i
      RETRY_WAITS = [ 30, 60 ].freeze

      # only: scenario names to run (default all), so a run can fit a small request quota.
      def initialize(manifest:, investigate:, confirm:, now: Time.now, only: nil, waits: RETRY_WAITS, sleeper: Kernel.method(:sleep))
        @manifest = manifest
        @investigate = investigate
        @confirm = confirm
        @window = manifest.window(now: now)
        @only = only
        @waits = waits
        @sleeper = sleeper
      end

      def call
        runs = @manifest.candidates
        runs = runs.select { |run| @only.include?(run.name) } if @only
        runs.flat_map { |run| results_for(run) }
      end

      private
        def results_for(run)
          expectations = DiagnosisCatalog.expectations_for(run.name)
          return [ Result.new(scenario: run.name, check: "scenario has diagnosis expectations", status: :inconclusive, detail: "the catalog has none for #{run.name.inspect}", claims: []) ] unless expectations

          outcome = outcome_for(run, expectations)
          expectations.map { |expectation| expectation.call(outcome, scenario: run.name) }
        rescue Toolkit::Investigation::InvalidAnswer => error
          expectations.map { |expectation| failed(run, expectation, "the model's answer could not be used: #{error.message}", :fail) }
        rescue Toolkit::InvestigationFailed, Toolkit::Transport::Error => error
          expectations.map { |expectation| failed(run, expectation, "could not investigate: #{error.message}", :inconclusive) }
        end

        def outcome_for(run, expectations)
          first = investigate(run)
          wants_repeat = expectations.any?(DiagnosisExpectations::RecallsEarlier)
          return DiagnosisOutcome.new(diagnosis: first, repeat: nil) unless wants_repeat && first.incident_id

          @confirm.call(first.incident_id)
          DiagnosisOutcome.new(diagnosis: first, repeat: investigate(run))
        end

        def investigate(run)
          attempts = 0
          begin
            @investigate.call(question: question(run), window: @window, service: @manifest.service)
          rescue Toolkit::Investigation::ProviderError => error
            raise unless error.message.match?(TRANSIENT) && attempts < @waits.size

            @sleeper.call(@waits[attempts])
            attempts += 1
            retry
          end
        end

        # It names the two releases to compare and never the fault.
        def question(run)
          "Release #{run.release} was deployed after #{@manifest.baseline_run.release}. What, if anything, is wrong with the newer release? Compare the two releases and look at failing requests."
        end

        def failed(run, expectation, detail, status)
          Result.new(scenario: run.name, check: expectation.description, status: status, detail: detail, claims: [])
        end
    end
  end
end
