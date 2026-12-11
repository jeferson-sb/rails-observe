module RailsObserve
  module Toolkit
    module Sentry
      # Sentry's web API, read-only, through the organization endpoints (the project-scoped issue list is deprecated). Returns Sentry's own
      # parsed JSON; turning it into the toolkit's value objects is the adapter's job. Only three GETs are allowed: the issue list, one
      # issue, and one event of an issue. Nothing that resolves, assigns, comments on or deletes is reachable.
      class Client
        SLUG = /\A[A-Za-z0-9_\-]+\z/
        ISSUE_ID = /\A\d+\z/
        EVENT_ID = /\A(?:latest|oldest|recommended|\h{32})\z/
        MAX_ISSUES = 100

        ALLOWLIST = Transport::Allowlist.new([
          [ "GET", %r{\A/api/0/organizations/[A-Za-z0-9_\-]+/issues/\z} ],
          [ "GET", %r{\A/api/0/organizations/[A-Za-z0-9_\-]+/issues/\d+/\z} ],
          [ "GET", %r{\A/api/0/organizations/[A-Za-z0-9_\-]+/issues/\d+/events/(?:latest|oldest|recommended|\h{32})/\z} ]
        ])

        # headers: `Authorization: Bearer <token>`, built by the settings from the environment variable that holds the token.
        def self.build(url:, organization:, **options)
          new(Transport::ReadOnlyClient.new(base_url: url, backend: "sentry", allowlist: ALLOWLIST, **options), organization: organization)
        end

        def initialize(http, organization:)
          raise InvalidQuery, "#{organization.inspect} is not a valid organization slug" unless SLUG.match?(organization.to_s)

          @http = http
          @organization = organization
          @validation = Transport::Validation.new(http.limits)
        end

        # Issues with events in the window. `project` is a slug; `query` is Sentry's search syntax, built by the adapter.
        def issues(window:, query:, project: nil, environment: nil, sort: "freq", limit: 20)
          @validation.window!(window)
          raise InvalidQuery, "limit must be an integer from 1 to #{MAX_ISSUES}" unless limit.is_a?(Integer) && limit.between?(1, MAX_ISSUES)
          raise InvalidQuery, "#{project.inspect} is not a valid project slug" if project && !SLUG.match?(project.to_s)

          json @http.get(
            "#{base}/issues/", "query" => query, "project" => project, "environment" => environment, "sort" => sort, "limit" => limit,
            "start" => window.from.utc.strftime("%Y-%m-%dT%H:%M:%S"), "end" => window.to.utc.strftime("%Y-%m-%dT%H:%M:%S")
          )
        end

        def issue(issue_id)
          json @http.get("#{base}/issues/#{issue_id!(issue_id)}/")
        end

        # One event of an issue, with its stack trace. `event_id` is an event id, or latest, oldest or recommended.
        def event(issue_id, event_id: "latest")
          raise InvalidQuery, "an event id is a 32-character hex string, or latest, oldest or recommended" unless EVENT_ID.match?(event_id.to_s)

          json @http.get("#{base}/issues/#{issue_id!(issue_id)}/events/#{event_id}/")
        end

        private
          def base
            "/api/0/organizations/#{@organization}"
          end

          def issue_id!(issue_id)
            raise InvalidQuery, "an issue id is a number" unless ISSUE_ID.match?(issue_id.to_s)

            issue_id
          end

          def json(response)
            Transport::JsonBody.parse(response)
          end
      end
    end
  end
end
