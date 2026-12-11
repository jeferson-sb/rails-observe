begin
  require "ruby_llm"
rescue LoadError
  raise RailsObserve::Toolkit::DependencyMissing,
    "the ruby_llm gem is not installed, and `investigate` needs it: run `gem install ruby_llm -v '~> 2.2.3'` (or `bundle install` in the toolkit)"
end
require "logger"

module RailsObserve
  module Toolkit
    module Investigation
      module Llm
        # The only file that uses the `ruby_llm` gem (ADR 0018), the same containment as the `mcp` gem has (ADR 0015).
        # It implements the two methods of the Llm interface on top of a chat with the configured provider, in an isolated
        # context, so nothing here touches the global configuration of any other user of the gem.
        #
        # Only chat, tools and structured output are used. The gem's agents, MCP client and code execution are not.
        class RubyLlmClient
          # A tool for ruby_llm made from a ModelTool: its name, description and JSON schema come from the catalog,
          # so the model is offered exactly what the MCP server offers and nothing the gem might add.
          class CatalogTool < ::RubyLLM::Tool
            def initialize(model_tool)
              super()
              @model_tool = model_tool
            end

            def name = @model_tool.name

            def description = @model_tool.description

            def parameters_schema = @model_tool.schema

            def execute(**arguments)
              @model_tool.call.call(arguments)
            end
          end

          PROVIDER_ERRORS = [ ::RubyLLM::Error, ::RubyLLM::ConfigurationError, ::RubyLLM::ModelNotFoundError, Faraday::Error ].freeze

          def initialize(settings:, api_key:, logger: Logger.new($stderr, level: Logger::WARN))
            @settings = settings
            @api_key = api_key
            @context = build_context(logger)
          end

          def explore(system:, task:, tools:, max_rounds:, max_tool_calls:)
            chat = new_chat
            chat.with_instructions(system)
            chat.with_tools(*tools.map { |tool| CatalogTool.new(tool) })
            chat.with_tool_options(rounds: max_rounds, calls: max_tool_calls)
            reply = ask(chat, task)
            Exploration.new(text: reply&.content.to_s, usage: usage_of(chat))
          end

          def conclude(system:, prompt:, schema:)
            chat = new_chat
            chat.with_instructions(system)
            chat.with_schema(schema)
            reply = ask(chat, prompt)
            Conclusion.new(text: reply_text(reply), usage: usage_of(chat))
          end

          private
            def build_context(logger)
              provider = @settings.provider
              key_setter = "#{provider}_api_key="
              base_setter = "#{provider}_api_base="
              api_key = @api_key
              settings = @settings
              ::RubyLLM.context do |config|
                raise ProviderError, "the installed ruby_llm has no provider named #{provider.inspect}" unless config.respond_to?(key_setter)

                config.public_send(key_setter, api_key)
                config.public_send(base_setter, settings.api_base) if settings.api_base && config.respond_to?(base_setter)
                config.request_timeout = settings.timeout
                config.max_retries = 1
                config.logger = logger
                config.log_bodies = false
              end
            end

            def new_chat
              chat = ::RubyLLM.chat(model: @settings.model, provider: @settings.provider.to_sym, assume_model_exists: true, context: @context)
              chat.with_max_output_tokens(@settings.max_output_tokens)
              chat
            end

            # Running out of tool rounds ends the exploring, it does not fail the investigation: the ledger keeps what was found.
            def ask(chat, prompt)
              chat.ask(prompt)
            rescue ::RubyLLM::ToolRoundLimitError
              nil
            rescue *PROVIDER_ERRORS => error
              raise ProviderError, safe_message(error)
            end

            def reply_text(reply)
              content = reply&.content
              content.is_a?(String) ? content : JSON.generate(content)
            end

            def usage_of(chat)
              tokens = chat.tokens
              Usage.new(input_tokens: tokens.input.to_i, output_tokens: tokens.output.to_i)
            end

            # What a provider says about a failure can echo the request; never let the key travel with it.
            def safe_message(error)
              message = "#{error.class.name.split('::').last}: #{error.message}"
              message = message.gsub(@api_key, "[key]") unless @api_key.to_s.empty?
              message[0, 400]
            end
        end
      end
    end
  end
end
