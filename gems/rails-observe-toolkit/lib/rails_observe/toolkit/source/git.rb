require "open3"
require "timeout"

module RailsObserve
  module Toolkit
    module Source
      # Runs git in the checkout, and nothing but the read-only commands the source reader needs. Arguments are
      # passed as a list, never through a shell, and the caller has already validated every path and revision.
      class Git
        ALLOWED_COMMANDS = %w[rev-parse cat-file show blame log].freeze
        ENVIRONMENT = { "GIT_TERMINAL_PROMPT" => "0", "LC_ALL" => "C" }.freeze

        def initialize(root:, timeout: 10)
          @root = root.to_s
          @timeout = timeout
        end

        # The command's standard output, or nil if git ran and said no (unknown revision, not a repository).
        # Raises Unavailable if git cannot be run at all.
        def run(*arguments)
          raise ArgumentError, "git #{arguments.first} is not one of the allowed commands" unless ALLOWED_COMMANDS.include?(arguments.first)

          output, _error, status = Timeout.timeout(@timeout) do
            Open3.capture3(ENVIRONMENT, "git", "-C", @root, "-c", "core.fsmonitor=false", *arguments)
          end
          status.success? ? output : nil
        rescue Errno::ENOENT
          raise Unavailable, "git is not installed"
        rescue Timeout::Error
          raise Unavailable, "git took longer than #{@timeout} seconds"
        end
      end
    end
  end
end
