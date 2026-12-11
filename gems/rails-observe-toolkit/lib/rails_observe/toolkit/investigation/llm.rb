module RailsObserve
  module Toolkit
    module Investigation
      # A model provider failed (bad key, rate limit, timeout, an answer the provider refused). The message never
      # contains the API key.
      class ProviderError < InvestigationFailed; end

      # A tool the model may call: a name, a description, a JSON schema for its arguments, and what it does.
      ModelTool = Data.define(:name, :description, :schema, :call)

      Exploration = Data.define(:text, :usage)
      Conclusion = Data.define(:text, :usage)

      # What the investigation needs from a model provider, and all it needs (ADR 0018). `Llm::RubyLlmClient` is the one
      # implementation that talks to a provider; tests use a scripted fake with the same two methods:
      #
      #   explore(system:, task:, tools:, max_rounds:, max_tool_calls:) -> Exploration
      #     The model may call `tools` (each ModelTool#call takes a Hash of arguments and returns a String).
      #   conclude(system:, prompt:, schema:) -> Conclusion
      #     One call with no tools, answering with JSON that matches `schema`.
      module Llm
      end
    end
  end
end
