module RailsObserve
  module Toolkit
    module Investigation
      # The `llm:` section of the settings file (ADR 0018). The key itself is never here, only the name of the
      # environment variable that holds it.
      Settings = Data.define(:provider, :model, :api_key_env, :api_base, :allowed_services, :max_tool_calls, :max_rounds, :max_total_tokens, :max_output_tokens, :timeout) do
        def allows?(service)
          allowed_services.include?(service)
        end
      end

      Settings::DEFAULTS = { max_tool_calls: 12, max_rounds: 6, max_total_tokens: 150_000, max_output_tokens: 4_000, timeout: 120 }.freeze
    end
  end
end
