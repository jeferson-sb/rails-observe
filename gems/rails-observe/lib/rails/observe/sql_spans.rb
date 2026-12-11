module Rails
  module Observe
    # Turns each ActiveRecord query into an OpenTelemetry client span. The OpenTelemetry Ruby
    # instrumentations only cover PostgreSQL/MySQL drivers, not SQLite, and the ActiveRecord one
    # traces model methods rather than SQL, so without this an N+1 or a slow query is invisible in traces.
    #
    # The statement is passed through SqlMask first: Rails can put literal values in the SQL text, and
    # those must not end up in traces.
    class SqlSpans
      MAX_STATEMENT_LENGTH = 2_000
      IGNORED_NAMES = %w[SCHEMA TRANSACTION].freeze

      def initialize(tracer:)
        @tracer = tracer
      end

      def record(payload:, duration_ms:)
        return if payload[:cached] || IGNORED_NAMES.include?(payload[:name])

        sql = SqlMask.call(payload[:sql])
        finished_at = Time.now
        span = @tracer.start_span(
          span_name(sql),
          kind: :client,
          start_timestamp: finished_at - (duration_ms / 1000.0),
          attributes: attributes(payload, sql)
        )
        span.finish(end_timestamp: finished_at)
      end

      private
        def span_name(sql)
          [ operation(sql), table(sql) ].compact.join(" ").presence || "SQL"
        end

        def attributes(payload, sql)
          {
            "db.system" => payload[:connection]&.adapter_name&.downcase,
            "db.statement" => sql.truncate(MAX_STATEMENT_LENGTH),
            "db.operation" => operation(sql),
            "db.sql.table" => table(sql)
          }.compact
        end

        def operation(sql)
          sql[/\A\s*(\w+)/, 1]&.upcase
        end

        def table(sql)
          sql[/\b(?:FROM|INTO|UPDATE)\s+"?(\w+)"?/i, 1]
        end
    end
  end
end
