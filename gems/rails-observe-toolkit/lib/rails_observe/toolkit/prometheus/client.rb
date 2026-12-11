module RailsObserve
  module Toolkit
    module Prometheus
      # Prometheus' HTTP API, read-only: instant and range queries, label values, readiness.
      # Returns Prometheus' own parsed JSON envelope (`status`, `data`, `warnings`) once it has
      # checked that the query was accepted.
      class Client
        LABEL_NAME = /\A[A-Za-z_][A-Za-z0-9_]*\z/

        ALLOWLIST = Transport::Allowlist.new([
          [ "GET", %r{\A/api/v1/query\z} ],
          [ "GET", %r{\A/api/v1/query_range\z} ],
          [ "GET", %r{\A/api/v1/label/[A-Za-z_][A-Za-z0-9_]*/values\z} ],
          [ "GET", %r{\A/-/ready\z} ]
        ])

        def self.build(url:, **options)
          new(Transport::ReadOnlyClient.new(base_url: url, backend: "prometheus", allowlist: ALLOWLIST, **options))
        end

        def initialize(http)
          @http = http
          @validation = Transport::Validation.new(http.limits)
        end

        # A PromQL expression evaluated at one moment (now, unless `at` is given).
        def query(expression:, at: nil)
          @validation.query!(expression)

          envelope accepting_promql { @http.get("/api/v1/query", "query" => expression, "time" => at&.to_f) }
        end

        # A PromQL expression evaluated every `step` seconds across the window.
        def query_range(expression:, window:, step:)
          @validation.query!(expression)
          @validation.window!(window)
          @validation.step!(window, step)

          envelope accepting_promql {
            @http.get("/api/v1/query_range", "query" => expression, "start" => window.from.to_f, "end" => window.to.to_f, "step" => step)
          }
        end

        # Values of one label, optionally restricted to series matching a selector.
        def label_values(label, match: nil, window: nil)
          raise InvalidQuery, "#{label.inspect} is not a valid label name" unless LABEL_NAME.match?(label.to_s)

          @validation.query!(match) if match
          @validation.window!(window) if window
          envelope accepting_promql {
            @http.get("/api/v1/label/#{label}/values", "match[]" => match, "start" => window&.from_unix, "end" => window&.to_unix)
          }
        end

        # For health checks: false when Prometheus answers "not ready"; connection problems still raise.
        def ready?
          @http.get("/-/ready").status == 200
        rescue Transport::HttpError
          false
        end

        private
          # Prometheus rejects a bad query with HTTP 400 or 422 and a JSON body naming the problem.
          def accepting_promql
            yield
          rescue Transport::HttpError => error
            raise unless [ 400, 422 ].include?(error.status)

            raise QueryRejected, rejection_message(error.body)
          end

          def envelope(response)
            body = Transport::JsonBody.parse(response)
            raise QueryRejected, rejection_message(response.body) unless body["status"] == "success"

            body
          end

          def rejection_message(raw_body)
            parsed = JSON.parse(raw_body)
            message = [ parsed["errorType"], parsed["error"] ].compact.join(": ")
            message.empty? ? raw_body.strip : message
          rescue JSON::ParserError
            raw_body.strip
          end
      end
    end
  end
end
