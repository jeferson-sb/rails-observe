module RailsObserve
  module Toolkit
    module Investigation
      # The model's answer was not usable at all (not JSON, wrong shape).
      class InvalidAnswer < InvestigationFailed; end

      Usage = Data.define(:input_tokens, :output_tokens) do
        def self.none = new(input_tokens: 0, output_tokens: 0)

        def total = input_tokens.to_i + output_tokens.to_i

        def +(other) = Usage.new(input_tokens: input_tokens.to_i + other.input_tokens.to_i, output_tokens: output_tokens.to_i + other.output_tokens.to_i)

        # Not named `*_tokens`: the redaction policy hides the value of any key containing `token`, which would hide these counts.
        def to_h = { input: input_tokens, output: output_tokens, total: total, unit: "tokens" }
      end

      # One explanation of the problem. `supporting` and `contradicting` hold ledger ids that exist; a hypothesis with no
      # supporting id is a `guess` and says so. `suggested_actions` are recommendations for a person; nothing runs them.
      Hypothesis = Data.define(:title, :explanation, :confidence, :supporting, :contradicting, :what_would_confirm, :suggested_actions, :guess) do
        def to_h
          { title: title, explanation: explanation, confidence: confidence, guess: guess, supporting: supporting, contradicting: contradicting,
            what_would_confirm: what_would_confirm, suggested_actions: suggested_actions }
        end
      end

      # What `investigate` returns (ADR 0004): ranked hypotheses, the queries run and what could not be checked.
      Diagnosis = Data.define(:question, :service, :summary, :hypotheses, :evidence, :queries, :limits, :recalled, :usage, :incident_id) do
        # The model's words (not the evidence, which the tools already redacted) pass through the policy before anyone sees them.
        def redact(policy)
          with(
            summary: policy.text(summary), limits: limits.map { |note| policy.text(note) },
            hypotheses: hypotheses.map do |hypothesis|
              hypothesis.with(
                title: policy.text(hypothesis.title), explanation: policy.text(hypothesis.explanation), what_would_confirm: policy.text(hypothesis.what_would_confirm),
                suggested_actions: hypothesis.suggested_actions.map { |action| policy.text(action) }
              )
            end
          )
        end

        def to_h
          {
            question: question, service: service, summary: summary, hypotheses: hypotheses.map(&:to_h), evidence: evidence.map(&:to_h),
            queries: queries, limits: limits, recalled: recalled, usage: usage.to_h, incident_id: incident_id
          }
        end
      end

      # Turns the model's JSON into a Diagnosis and checks every citation against the ledger (ADR 0004). The model is
      # never trusted: an id it made up is dropped, a hypothesis that cites nothing real is marked a guess and capped
      # at low confidence, and `high` needs two distinct supporting entries. Everything the checks changed is reported
      # in `limits`, so a reader can see how much of the answer survived.
      module Verifier
        CONFIDENCES = %w[high medium low].freeze
        MAX_HYPOTHESES = 5
        MAX_TEXT = 1_500
        MAX_ITEMS = 6

        SCHEMA = {
          "type" => "object",
          "properties" => {
            "summary" => { "type" => "string", "description" => "Two or three sentences: the most likely cause and how sure you are, or that the evidence is inconclusive." },
            "hypotheses" => {
              "type" => "array",
              "description" => "Explanations of the problem, most likely first. Empty if the evidence does not support one.",
              "items" => {
                "type" => "object",
                "properties" => {
                  "title" => { "type" => "string" },
                  "explanation" => { "type" => "string", "description" => "Why the evidence points here, in plain language. Do not state numbers that are not in the evidence." },
                  "confidence" => { "type" => "string", "enum" => CONFIDENCES },
                  "supporting" => { "type" => "array", "items" => { "type" => "string" }, "description" => "Evidence ids (such as F1) that support this." },
                  "contradicting" => { "type" => "array", "items" => { "type" => "string" }, "description" => "Evidence ids that argue against this." },
                  "what_would_confirm" => { "type" => "string", "description" => "What a person could check to confirm or rule this out." },
                  "suggested_actions" => { "type" => "array", "items" => { "type" => "string" }, "description" => "What a person could do. These are recommendations; nothing will run them." }
                },
                "required" => %w[title explanation confidence supporting what_would_confirm]
              }
            },
            "could_not_check" => { "type" => "array", "items" => { "type" => "string" }, "description" => "Things that matter but that the evidence could not show." }
          },
          "required" => %w[summary hypotheses could_not_check]
        }.freeze

        def self.call(text, ledger:, question:, service:, usage:, recalled: [])
          answer = parse(text)
          notes = []
          hypotheses = Array(answer["hypotheses"]).first(MAX_HYPOTHESES).filter_map { |raw| hypothesis(raw, ledger, notes) }
          hypotheses = hypotheses.sort_by.with_index { |entry, index| [ entry.guess ? 1 : 0, index ] }
          dropped = Array(answer["hypotheses"]).size - MAX_HYPOTHESES
          notes << "#{dropped} more hypothesis(es) from the model were left out." if dropped.positive?
          limits = ledger.limits + strings(answer["could_not_check"]) + notes

          Diagnosis.new(
            question: question, service: service, summary: text_of(answer["summary"]), hypotheses: hypotheses, evidence: ledger.entries, queries: ledger.queries,
            limits: limits.uniq, recalled: recalled, usage: usage, incident_id: nil
          )
        end

        def self.parse(text)
          json = text.to_s.strip.sub(/\A```(?:json)?\s*/, "").sub(/\s*```\z/, "")
          answer = JSON.parse(json)
          raise InvalidAnswer, "the model's answer was not a JSON object" unless answer.is_a?(Hash)

          answer
        rescue JSON::ParserError
          raise InvalidAnswer, "the model's answer was not valid JSON"
        end

        def self.hypothesis(raw, ledger, notes)
          return nil unless raw.is_a?(Hash) && raw["title"].is_a?(String)

          title = text_of(raw["title"])
          supporting, unknown = split_ids(raw["supporting"], ledger)
          contradicting, unknown_against = split_ids(raw["contradicting"], ledger)
          invented = unknown + unknown_against
          notes << "#{title.inspect}: removed citation(s) that are not in the evidence: #{invented.uniq.join(', ')}." if invented.any?

          confidence = CONFIDENCES.include?(raw["confidence"]) ? raw["confidence"] : "low"
          guess = supporting.empty?
          if guess
            confidence = "low"
            notes << "#{title.inspect} cites no evidence, so it is shown as a guess."
          elsif confidence == "high" && supporting.size < 2
            confidence = "medium"
            notes << "#{title.inspect}: confidence lowered from high to medium because only one piece of evidence supports it."
          end

          Hypothesis.new(
            title: title, explanation: text_of(raw["explanation"]), confidence: confidence, supporting: supporting, contradicting: contradicting,
            what_would_confirm: text_of(raw["what_would_confirm"]), suggested_actions: strings(raw["suggested_actions"]), guess: guess
          )
        end

        def self.split_ids(value, ledger)
          ids = Array(value).filter_map { |id| id.to_s.strip if id.is_a?(String) }.uniq
          ids.partition { |id| ledger.known?(id) }
        end

        def self.strings(value)
          Array(value).filter_map { |item| text_of(item) if item.is_a?(String) && !item.strip.empty? }.first(MAX_ITEMS)
        end

        def self.text_of(value)
          value.is_a?(String) ? value.strip[0, MAX_TEXT] : ""
        end
        private_class_method :parse, :hypothesis, :split_ids, :strings, :text_of
      end
    end
  end
end
