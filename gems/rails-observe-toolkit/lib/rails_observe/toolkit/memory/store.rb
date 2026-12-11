module RailsObserve
  module Toolkit
    module Memory
      # The incident memory (ADR 0005, ADR 0018): a SQLite file, and the only thing the toolkit writes. Everything that is
      # stored passes through the redaction policy first, so the file never holds what the outputs would hide. Every
      # statement is parameterised; nothing from a finding or a model is ever placed in SQL text.
      class Store
        SCHEMA_VERSION = 1
        MAX_RECALL = 5
        MAX_TEXT = 4_000

        def self.open(path:, policy:, now: -> { Time.now })
          new(path: path, policy: policy, now: now)
        end

        def initialize(path:, policy:, now: -> { Time.now })
          load_gem
          @policy = policy
          @now = now
          FileUtils.mkdir_p(File.dirname(path))
          @db = SQLite3::Database.new(path)
          File.chmod(0o600, path)
          @db.results_as_hash = true
          migrate
        end

        def close
          @db.close unless @db.closed?
        end

        # Stores a new incident as `proposed`; a person confirms or rejects it later with #give_feedback.
        def record(service:, question:, summary:, diagnosis:, endpoint: nil, release: nil, signatures: [])
          stamp = timestamp
          signatures = signatures.map { |signature| clean(signature, 200) }.uniq
          @db.transaction do
            @db.execute(
              "INSERT INTO incidents (service, question, endpoint, release, summary, diagnosis, status, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, 'proposed', ?, ?)",
              [ service, clean(question), clean(endpoint, 200), clean(release, 200), clean(summary), JSON.generate(@policy.value(diagnosis)), stamp, stamp ]
            )
            id = @db.last_insert_row_id
            signatures.each { |signature| @db.execute("INSERT INTO signatures (incident_id, signature) VALUES (?, ?)", [ id, signature ]) }
            find(id)
          end
        end

        def find(id)
          row = @db.get_first_row("SELECT * FROM incidents WHERE id = ?", [ Integer(id) ])
          row && build(row)
        rescue ArgumentError, TypeError
          nil
        end

        def recent(service: nil, limit: 20)
          rows = if service
            @db.execute("SELECT * FROM incidents WHERE service = ? ORDER BY id DESC LIMIT ?", [ service, limit ])
          else
            @db.execute("SELECT * FROM incidents ORDER BY id DESC LIMIT ?", [ limit ])
          end
          rows.map { |row| build(row) }
        end

        # Earlier incidents of this service that share a signature (an exact repeat) or the endpoint (the same place),
        # confirmed ones first, then the more specific match, then the newest. They are hints with their history.
        def recall(service:, signatures: [], endpoint: nil, exclude_id: nil, limit: MAX_RECALL)
          matches = {}
          exact_matches(service, signatures).each { |row| matches[row["id"]] = [ row, "same signature as this investigation" ] }
          endpoint_matches(service, endpoint).each { |row| matches[row["id"]] ||= [ row, "same endpoint (#{endpoint})" ] }
          matches.delete(exclude_id)

          ranked = matches.values.sort_by { |row, reason| [ rank(row), reason.start_with?("same signature") ? 0 : 1, -row["id"] ] }
          ranked.first(limit).map { |row, reason| Recall.new(incident: build(row), reason: reason) }
        end

        # A person's verdict on an incident. Returns the updated incident, or nil when there is no such incident.
        def give_feedback(id, verdict:, cause: nil, resolution: nil)
          raise ArgumentError, "verdict must be confirmed or rejected" unless %w[confirmed rejected].include?(verdict.to_s)
          return nil unless find(id)

          @db.execute(
            "UPDATE incidents SET status = ?, cause = ?, resolution = ?, updated_at = ? WHERE id = ?",
            [ verdict.to_s, clean(cause), clean(resolution), timestamp, Integer(id) ]
          )
          find(id)
        end

        private
          def load_gem
            require "sqlite3"
          rescue LoadError
            raise DependencyMissing, "the sqlite3 gem is not installed, and incident memory needs it: run `gem install sqlite3 -v '~> 2.10'` (or `bundle install` in the toolkit)"
          end

          def migrate
            version = @db.get_first_value("PRAGMA user_version").to_i
            raise Error, "the incident memory was written by a newer version of rails-observe (schema #{version})" if version > SCHEMA_VERSION
            return if version == SCHEMA_VERSION

            @db.transaction do
              @db.execute_batch(<<~SQL)
                CREATE TABLE incidents (
                  id INTEGER PRIMARY KEY AUTOINCREMENT,
                  service TEXT NOT NULL,
                  question TEXT,
                  endpoint TEXT,
                  release TEXT,
                  summary TEXT,
                  diagnosis TEXT NOT NULL,
                  status TEXT NOT NULL DEFAULT 'proposed' CHECK (status IN ('proposed', 'confirmed', 'rejected')),
                  cause TEXT,
                  resolution TEXT,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL
                );
                CREATE INDEX incidents_service_endpoint ON incidents (service, endpoint);
                CREATE TABLE signatures (
                  incident_id INTEGER NOT NULL REFERENCES incidents (id) ON DELETE CASCADE,
                  signature TEXT NOT NULL
                );
                CREATE INDEX signatures_signature ON signatures (signature);
              SQL
              @db.execute("PRAGMA user_version = #{SCHEMA_VERSION}")
            end
          end

          def exact_matches(service, signatures)
            return [] if signatures.empty?

            marks = Array.new(signatures.size, "?").join(", ")
            @db.execute(
              "SELECT DISTINCT incidents.* FROM incidents JOIN signatures ON signatures.incident_id = incidents.id WHERE incidents.service = ? AND signatures.signature IN (#{marks})",
              [ service, *signatures ]
            )
          end

          def endpoint_matches(service, endpoint)
            return [] unless endpoint

            @db.execute("SELECT * FROM incidents WHERE service = ? AND endpoint = ?", [ service, endpoint ])
          end

          # Confirmed incidents carry the most information, then proposed ones, and rejected ones last: they are shown so a
          # hypothesis that was already ruled out is not proposed again.
          def rank(row)
            { "confirmed" => 0, "proposed" => 1, "rejected" => 2 }.fetch(row["status"])
          end

          def build(row)
            signatures = @db.execute("SELECT signature FROM signatures WHERE incident_id = ? ORDER BY rowid", [ row["id"] ]).map { |entry| entry["signature"] }
            Incident.new(
              id: row["id"], service: row["service"], question: row["question"], endpoint: row["endpoint"], release: row["release"],
              signatures: signatures, summary: row["summary"], diagnosis: JSON.parse(row["diagnosis"], symbolize_names: true), status: row["status"],
              cause: row["cause"], resolution: row["resolution"], created_at: row["created_at"], updated_at: row["updated_at"]
            )
          end

          def clean(text, limit = MAX_TEXT)
            return nil if text.nil?

            @policy.text(text.to_s)[0, limit]
          end

          def timestamp
            @now.call.utc.iso8601
          end
      end
    end
  end
end
