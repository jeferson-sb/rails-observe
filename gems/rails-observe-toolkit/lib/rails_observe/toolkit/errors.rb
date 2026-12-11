module RailsObserve
  module Toolkit
    class Error < StandardError; end

    # The caller asked for something the toolkit refuses to send: a bad time window, too many
    # points, an oversized query. Nothing reached the backend.
    class InvalidQuery < Error; end

    # The backend understood the request and rejected the query (syntax error, for example).
    class QueryRejected < Error; end

    # The adapter's backend does not offer this capability (Prometheus has no traces).
    class Unsupported < Error; end

    # A gem that only some commands need (`mcp`, `ruby_llm`, `sqlite3`) is not installed. Reported as a usage problem,
    # with the command that installs it.
    class DependencyMissing < Error; end

    # A setting forbids what was asked (for example sending a service's findings to a model provider).
    class NotAllowed < Error; end

    # The model or its provider failed, or gave an answer that could not be used.
    class InvestigationFailed < Error; end

    module Transport
      class Error < Toolkit::Error; end

      # The request is not on the endpoint allowlist. Raised before any network access.
      class ForbiddenRequest < Error; end

      # The per-investigation call budget is spent.
      class BudgetExceeded < Error; end

      class RequestTimeout < Error; end

      class ConnectionFailed < Error; end

      # The response is larger than the limit; the rest was not downloaded.
      class ResponseTooLarge < Error; end

      # The backend answered, but not with what its API promises (not JSON, for example).
      class InvalidResponse < Error; end

      class HttpError < Error
        MAX_BODY_LENGTH = 2_000

        attr_reader :status, :body

        def initialize(status:, body:)
          @status = status
          @body = body.to_s.scrub[0, MAX_BODY_LENGTH]
          super("HTTP #{status}: #{@body[0, 200]}")
        end
      end

      class NotFound < HttpError; end
    end
  end
end
