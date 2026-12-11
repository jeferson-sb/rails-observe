module RailsObserve
  module Toolkit
    module Investigation
      # The tools the model may call during `explore`: exactly the catalog the MCP server serves, so the loop adds no
      # capability of its own (ADR 0003, ADR 0018). Every result is recorded in the ledger, which gives each finding the
      # id the model will cite, and every call counts against one budget for the whole investigation.
      class Tools
        BUDGET_MESSAGE = "The tool call budget for this investigation is spent. Do not call more tools; conclude from what you have.".freeze

        def initialize(config:, backends:, now:, ledger:, max_calls:)
          @config = config
          @backends = backends
          @now = now
          @ledger = ledger
          @max_calls = max_calls
          @calls = 0
          @seen = {}
        end

        attr_reader :calls

        def model_tools
          Mcp::Catalog.tools.map do |spec|
            ModelTool.new(name: spec.name, description: spec.description, schema: schema_for(spec), call: ->(arguments) { run(spec, arguments) })
          end
        end

        private
          # The same tool with the same arguments is answered from what this investigation already holds: nothing is queried and no
          # budget is spent. In the first real run a model asked for the same findings three times and used most of its calls on it.
          def run(spec, arguments)
            arguments = symbolize(arguments)
            key = [ spec.name, JSON.generate(arguments.sort_by { |name, _| name.to_s }) ]
            return JSON.generate(repeated_call: repeat_message(spec.name, @seen[key])) if @seen.key?(key)
            return JSON.generate(error: BUDGET_MESSAGE) if @calls >= @max_calls

            @calls += 1
            context = Mcp::ToolContext.new(config: @config, backends: @backends, now: @now)
            text = spec.handler.call(Mcp::Arguments.new(arguments, allowed: spec.properties.keys), context)
            annotate(spec.name, text, key)
          rescue Toolkit::Error => error
            JSON.generate(error: @config.redaction_policy.text(Scrub.text(error.message)))
          end

          # The model reads the envelope the tool returned, with each finding's id added. Only a call that succeeded is remembered, so a
          # failure that may have been temporary can be tried again.
          def annotate(tool, text, key)
            payload = JSON.parse(text, symbolize_names: true)
            result = @ledger.add_result(tool, payload[:result])
            @seen[key] = evidence_ids(result)
            JSON.generate(payload.merge(result: result))
          rescue JSON::ParserError
            text
          end

          def evidence_ids(result)
            items = result.is_a?(Hash) ? result[:findings] : result
            Array(items).filter_map { |item| item[:id] if item.is_a?(Hash) }.uniq
          end

          def repeat_message(tool, ids)
            held = ids.empty? ? "it found nothing" : "its findings are #{ids.join(', ')}"
            "You already called #{tool} with exactly these arguments, and #{held}, in the earlier result above. Nothing was queried again. Use that result, or call it with different arguments."
          end

          def schema_for(spec)
            JSON.parse(JSON.generate(type: "object", properties: spec.properties, required: spec.required, additionalProperties: false))
          end

          def symbolize(arguments)
            arguments.to_h.transform_keys(&:to_sym)
          end
      end
    end
  end
end
