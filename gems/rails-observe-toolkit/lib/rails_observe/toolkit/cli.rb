require "rails_observe/toolkit"

module RailsObserve
  module Toolkit
    module Cli
      # A mistake in how the tool was called or configured: reported without a backtrace, exit status 2.
      class UsageError < Toolkit::Error; end
    end
  end
end

require_relative "cli/duration"
require_relative "cli/config"
require_relative "cli/backends"
require_relative "cli/formatter"
require_relative "cli/commands/base"
require_relative "cli/commands/slow"
require_relative "cli/commands/deploy_diff"
require_relative "cli/commands/self_time"
require_relative "cli/commands/repeated_queries"
require_relative "cli/commands/deploys"
require_relative "cli/commands/explain"
require_relative "cli/commands/mcp"
require_relative "cli/commands/investigate"
require_relative "cli/commands/feedback"
require_relative "cli/commands/incidents"
require_relative "cli/commands/doctor"
require_relative "cli/app"
