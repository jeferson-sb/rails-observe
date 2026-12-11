module Rails
  module Observe
    # Which version of the code is running. Every span and event carries it, so the toolkit
    # can compare behaviour before and after a deploy and read the right source for a stack trace.
    module Release
      ENV_KEYS = %w[RAILS_OBSERVE_RELEASE GIT_SHA KAMAL_VERSION SOURCE_VERSION].freeze
      UNKNOWN = "unknown"

      class << self
        # Looks in the environment (Kamal sets KAMAL_VERSION to the deployed git SHA), then a
        # REVISION file (Capistrano), then git itself.
        def detect(root:, env: ENV)
          from_env(env) || from_revision_file(root) || from_git(root) || UNKNOWN
        end

        private
          def from_env(env)
            ENV_KEYS.filter_map { |key| env[key].presence }.first
          end

          def from_revision_file(root)
            file = Pathname(root).join("REVISION")
            file.read.strip.presence if file.file?
          end

          def from_git(root)
            output, status = Open3.capture2("git", "-C", root.to_s, "rev-parse", "HEAD", err: File::NULL)
            output.strip.presence if status.success?
          rescue SystemCallError
            nil
          end
      end
    end
  end
end
