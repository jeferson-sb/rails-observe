module RailsObserve
  module Toolkit
    module Cli
      module Commands
        class Mcp < Base
          NAME = "mcp".freeze
          USAGE = "mcp".freeze
          SUMMARY = "Serve the analyzers as read-only tools over MCP on standard input and output, for an AI agent to call.".freeze
          COMMON_OPTIONS = [].freeze

          private
            def execute(_options, _arguments)
              require "rails_observe/toolkit/mcp"
              Toolkit::Mcp::Server.new(config: context.config).run
              0
            end
        end
      end
    end
  end
end
