module RailsObserve
  module Toolkit
    module Transport
      # The only requests a backend client may send, as [verb, path pattern] rules. Matching is on the
      # endpoint, not just the verb, because some query APIs are POSTs and some GETs are not queries.
      class Allowlist
        # Letters, digits and . _ - / only: no query string, no encoding tricks, no host.
        SAFE_PATH = %r{\A/(?!/)[A-Za-z0-9._\-/]*\z}

        def initialize(rules)
          @rules = rules.map { |verb, pattern| [ verb.to_s.upcase, pattern ] }.freeze
        end

        def permit?(verb, path)
          safe_path?(path) && @rules.any? { |allowed_verb, pattern| allowed_verb == verb.to_s.upcase && pattern.match?(path) }
        end

        def check!(verb, path)
          return if permit?(verb, path)

          raise ForbiddenRequest, "#{verb} #{path.inspect} is not an allowed endpoint"
        end

        private
          def safe_path?(path)
            path.is_a?(String) && SAFE_PATH.match?(path) && !path.include?("//") &&
              path.split("/").none? { |segment| segment == ".." || segment == "." }
          end
      end
    end
  end
end
