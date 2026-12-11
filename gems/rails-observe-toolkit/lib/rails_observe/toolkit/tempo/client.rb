module RailsObserve
  module Toolkit
    module Tempo
      # Grafana Tempo's HTTP API, read-only: TraceQL search, trace by id, tag discovery, readiness.
      # Returns Tempo's own parsed JSON; turning that into the toolkit's value objects is the
      # adapter's job.
      class Client
        # Tempo drops leading zeros from the ids it returns, so real ids are often 30 or 31 characters
        # (about 1 in 10 in practice), and 16-character ids from 64-bit tracers are valid too.
        TRACE_ID = /\A\h{1,32}\z/
        TAG_NAME = /\A[A-Za-z0-9_.\-]+\z/

        ALLOWLIST = Transport::Allowlist.new([
          [ "GET", %r{\A/api/search\z} ],
          [ "GET", %r{\A/api/search/tags\z} ],
          [ "GET", %r{\A/api/search/tag/[A-Za-z0-9_.\-]+/values\z} ],
          [ "GET", %r{\A/api/traces/\h{1,32}\z} ],
          [ "GET", %r{\A/ready\z} ]
        ])

        # headers: credentials or a tenant, for example { "X-Scope-OrgID" => "acme" }
        def self.build(url:, **options)
          new(Transport::ReadOnlyClient.new(base_url: url, backend: "tempo", allowlist: ALLOWLIST, **options))
        end

        def initialize(http)
          @http = http
          @validation = Transport::Validation.new(http.limits)
        end

        # TraceQL search, for example `{ resource.service.name = "shop" && duration > 200ms }`.
        def search(query:, window:, limit: 20)
          @validation.query!(query)
          @validation.window!(window)
          @validation.limit!(limit)

          json rejecting_bad_queries {
            @http.get("/api/search", "q" => query, "start" => window.from_unix, "end" => window.to_unix, "limit" => limit)
          }
        end

        # All spans of one trace, as OTLP JSON. Raises Transport::NotFound if Tempo does not have it.
        # Passing the window the trace falls in lets Tempo skip blocks outside it.
        def trace(trace_id, window: nil)
          raise InvalidQuery, "a trace id is a string of 1 to 32 hex characters" unless trace_id.is_a?(String) && TRACE_ID.match?(trace_id)

          @validation.window!(window) if window
          json @http.get("/api/traces/#{trace_id}", "start" => window&.from_unix, "end" => window&.to_unix)
        end

        # Attribute names Tempo has seen, such as `resource.service.name` or `span.http.method`.
        def tags(window: nil)
          @validation.window!(window) if window
          json @http.get("/api/search/tags", "start" => window&.from_unix, "end" => window&.to_unix)
        end

        def tag_values(tag, window: nil)
          raise InvalidQuery, "#{tag.inspect} is not a valid tag name" unless TAG_NAME.match?(tag.to_s)

          @validation.window!(window) if window
          json @http.get("/api/search/tag/#{tag}/values", "start" => window&.from_unix, "end" => window&.to_unix)
        end

        # For health checks: false when Tempo answers "not ready"; connection problems still raise.
        def ready?
          @http.get("/ready").status == 200
        rescue Transport::HttpError
          false
        end

        private
          def json(response)
            Transport::JsonBody.parse(response)
          end

          # Tempo answers a TraceQL syntax error with HTTP 400 and the parser message as text.
          def rejecting_bad_queries
            yield
          rescue Transport::HttpError => error
            raise QueryRejected, error.body.strip if error.status == 400

            raise
          end
      end
    end
  end
end
