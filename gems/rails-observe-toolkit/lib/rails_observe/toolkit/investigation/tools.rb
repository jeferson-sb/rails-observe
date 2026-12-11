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
        end

        attr_reader :calls

        def model_tools
          Mcp::Catalog.tools.map do |spec|
            ModelTool.new(name: spec.name, description: spec.description, schema: schema_for(spec), call: ->(arguments) { run(spec, arguments) })
          end
        end

        private
          def run(spec, arguments)
            return JSON.generate(error: BUDGET_MESSAGE) if @calls >= @max_calls

            @calls += 1
            context = Mcp::ToolContext.new(config: @config, backends: @backends, now: @now)
            text = spec.handler.call(Mcp::Arguments.new(symbolize(arguments), allowed: spec.properties.keys), context)
            annotate(spec.name, text)
          rescue Toolkit::Error => error
            JSON.generate(error: @config.redaction_policy.text(Scrub.text(error.message)))
          end

          # The model reads the envelope the tool returned, with each finding's id added.
          def annotate(tool, text)
            payload = JSON.parse(text, symbolize_names: true)
            JSON.generate(payload.merge(result: @ledger.add_result(tool, payload[:result])))
          rescue JSON::ParserError
            text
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
