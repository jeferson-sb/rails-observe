module RailsObserve
  module Toolkit
    module Loki
      # Grafana Loki's HTTP API, read-only: LogQL range queries, label discovery, readiness. Returns Loki's own parsed JSON;
      # turning that into the toolkit's value objects is the adapter's job. Pushing logs is a POST to another path and is not
      # on the allowlist, so this client cannot write.
      class Client
        LABEL_NAME = /\A[A-Za-z_][A-Za-z0-9_]*\z/

        ALLOWLIST = Transport::Allowlist.new([
          [ "GET", %r{\A/loki/api/v1/query_range\z} ],
          [ "GET", %r{\A/loki/api/v1/labels\z} ],
          [ "GET", %r{\A/loki/api/v1/label/[A-Za-z_][A-Za-z0-9_]*/values\z} ],
          [ "GET", %r{\A/ready\z} ]
        ])

        # headers: credentials or a tenant, for example { "X-Scope-OrgID" => "acme" }
        def self.build(url:, **options)
          new(Transport::ReadOnlyClient.new(base_url: url, backend: "loki", allowlist: ALLOWLIST, **options))
        end

        def initialize(http)
          @http = http
          @validation = Transport::Validation.new(http.limits)
        end

        # A LogQL query over a window, newest lines first.
        def query_range(query:, window:, limit: 100)
          @validation.query!(query)
          @validation.window!(window)
          @validation.limit!(limit)

          json rejecting_bad_queries {
            @http.get("/loki/api/v1/query_range", "query" => query, "start" => nanoseconds(window.from), "end" => nanoseconds(window.to), "limit" => limit, "direction" => "backward")
          }
        end

        def labels(window: nil)
          @validation.window!(window) if window
          json @http.get("/loki/api/v1/labels", "start" => window && nanoseconds(window.from), "end" => window && nanoseconds(window.to))
        end

        def label_values(label, window: nil)
          raise InvalidQuery, "#{label.inspect} is not a valid label name" unless LABEL_NAME.match?(label.to_s)

          @validation.window!(window) if window
          json @http.get("/loki/api/v1/label/#{label}/values", "start" => window && nanoseconds(window.from), "end" => window && nanoseconds(window.to))
        end

        # For health checks: false when Loki answers "not ready" (it says so for a few seconds after starting).
        def ready?
          @http.get("/ready").status == 200
        rescue Transport::HttpError
          false
        end

        private
          def nanoseconds(time)
            (time.to_i * 1_000_000_000) + time.nsec
          end

          def json(response)
            Transport::JsonBody.parse(response)
          end

          # Loki answers a LogQL syntax error with HTTP 400 and the parser message as text.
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
