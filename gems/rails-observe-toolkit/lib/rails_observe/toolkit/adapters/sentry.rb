module RailsObserve
  module Toolkit
    module Adapters
      # The `errors` capability, backed by Sentry: issues (Sentry's own groups of similar errors) and the stack trace of one of their events.
      class Sentry < Base
        CAPABILITIES = %i[errors].freeze
        SAFE_FILTER = /\A[\w.\-:+@\/]+\z/
        MAX_TEXT = 1_000

        # url_template is not needed: Sentry returns a permalink for every issue.
        def initialize(client, project: nil)
          @client = client
          @project = project
        end

        # Unresolved issues with events in the window, most frequent first. `release` and `environment` narrow them.
        def list_issues(window:, release: nil, environment: nil, sort: "freq", limit: 20)
          query = search(release)
          Array(@client.issues(window: window, query: query, project: @project, environment: environment && filter!(environment, "environment"), sort: sort, limit: limit))
            .map { |raw| issue(raw, query) }
        end

        def get_issue(id)
          issue(@client.issue(id), nil)
        end

        # The latest event of an issue by default, or a given one, with the stack of the exception that was raised.
        def get_event(issue_id:, event_id: "latest")
          raw = @client.event(issue_id, event_id: event_id)
          value = exception_value(raw)
          ErrorEvent.new(
            id: raw["eventID"] || raw["id"], issue_id: issue_id.to_s, time: time(raw["dateCreated"]), exception_class: value["type"].to_s, message: text(value["value"] || raw["message"]),
            frames: frames(value), release: release_of(raw), environment: tag(raw, "environment"), trace_id: raw.dig("contexts", "trace", "trace_id"),
            handled: value.dig("mechanism", "handled"), url: nil, raw: raw
          )
        end

        private
          # Sentry's search syntax: only values made of plain characters are accepted, so nothing can add a term.
          def search(release)
            terms = [ "is:unresolved" ]
            terms << "release:#{filter!(release, 'release')}" if release
            terms.join(" ")
          end

          def filter!(value, name)
            raise InvalidQuery, "#{name} may contain only letters, digits and . _ - : + @ /" unless value.is_a?(String) && SAFE_FILTER.match?(value) && value.length <= 200

            value
          end

          def issue(raw, query)
            Issue.new(
              id: raw["id"].to_s, short_id: raw["shortId"], title: text(raw["title"]), culprit: text(raw["culprit"]), level: raw["level"], status: raw["status"], platform: raw["platform"],
              event_count: raw["count"].to_i, user_count: raw["userCount"].to_i, first_seen: time(raw["firstSeen"]), last_seen: time(raw["lastSeen"]),
              project: raw.dig("project", "slug"), query: query, url: raw["permalink"], raw: raw
            )
          end

          # The last exception of a chain is the one that was raised; earlier ones are its causes.
          def exception_value(raw)
            entry = Array(raw["entries"]).find { |item| item["type"] == "exception" }
            Array(entry&.dig("data", "values")).last || {}
          end

          # Sentry lists frames oldest first, with the one that raised last. Analyzers read newest first, like a Ruby backtrace.
          def frames(value)
            Array(value.dig("stacktrace", "frames")).reverse.filter_map do |frame|
              path = frame["filename"] || frame["absPath"]
              next unless path

              { path: path.to_s, line: frame["lineNo"].to_i, label: frame["function"], in_app: frame["inApp"] == true, module: frame["module"] }
            end
          end

          def release_of(raw)
            release = raw["release"]
            release.is_a?(Hash) ? release["version"] : release
          end

          def tag(raw, key)
            Array(raw["tags"]).find { |item| item["key"] == key }&.fetch("value", nil)
          end

          def time(value)
            Time.iso8601(value.to_s).utc if value
          rescue ArgumentError
            nil
          end

          def text(value)
            value.to_s[0, MAX_TEXT]
          end
      end
    end
  end
end
