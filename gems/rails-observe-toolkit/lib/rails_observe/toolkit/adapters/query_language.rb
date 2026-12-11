module RailsObserve
  module Toolkit
    module Adapters
      # Adapters turn intent ("slow requests of this release") into the backend's query language. Callers
      # never write TraceQL or PromQL, and any value they supply goes through Quoting.string, so a
      # service name or endpoint cannot break out of its string and change the query.
      module Quoting
        MAX_LENGTH = 200

        def self.string(value, what: "value")
          raise InvalidQuery, "#{what} must be a string" unless value.is_a?(String)
          raise InvalidQuery, "#{what} must not be empty" if value.empty?
          raise InvalidQuery, "#{what} is longer than #{MAX_LENGTH} characters" if value.length > MAX_LENGTH
          raise InvalidQuery, "#{what} must not contain control characters" if value.match?(/[[:cntrl:]]/)

          %("#{value.gsub("\\") { "\\\\" }.gsub('"') { '\\"' }}")
        end
      end

      # Builds TraceQL for Tempo. Always limited to server spans, so `duration` and `status` describe the
      # request itself and not some inner span.
      module TraceQL
        def self.request_spans(service: nil, endpoint: nil, release: nil, min_duration_ms: nil, errors_only: false)
          conditions = [ "kind = server" ]
          conditions << "resource.service.name = #{Quoting.string(service, what: 'service')}" if service
          conditions << "name = #{Quoting.string(endpoint, what: 'endpoint')}" if endpoint
          conditions << "resource.service.version = #{Quoting.string(release, what: 'release')}" if release
          conditions << "duration > #{duration(min_duration_ms)}" if min_duration_ms
          conditions << "status = error" if errors_only
          "{ #{conditions.join(' && ')} }"
        end

        def self.duration(milliseconds)
          raise InvalidQuery, "min_duration_ms must be a positive number" unless milliseconds.is_a?(Numeric) && milliseconds.finite? && milliseconds.positive?

          "#{(milliseconds * 1_000).round}us"
        end
        private_class_method :duration
      end

      # Builds LogQL for Loki: a stream selector on the labels the shipper sets (service, release, event), then filters on the line.
      # Every supplied value is quoted by Quoting.string, so nothing a caller passes can end a string and add to the query.
      module LogQL
        TRACE_ID = /\A\h{1,32}\z/

        def self.events(service:, release: nil, event: nil, trace_id: nil, contains: nil)
          raise InvalidQuery, "service is required to search logs" if service.nil?

          matchers = [ "service=#{Quoting.string(service, what: 'service')}" ]
          matchers << "release=#{Quoting.string(release, what: 'release')}" if release
          matchers << "event=#{Quoting.string(event, what: 'event')}" if event
          query = "{#{matchers.join(', ')}}"
          query += " |= #{Quoting.string(contains, what: 'contains')}" if contains
          query += %( | json trace_id="trace_id" | __error__="" | trace_id=#{Quoting.string(trace_id, what: 'trace_id')}) if trace_id && valid_trace_id!(trace_id)
          query
        end

        def self.valid_trace_id!(trace_id)
          raise InvalidQuery, "a trace id is a string of 1 to 32 hex characters" unless trace_id.is_a?(String) && TRACE_ID.match?(trace_id)

          true
        end
        private_class_method :valid_trace_id!
      end

      # Builds PromQL over the span metrics Tempo's generator writes (traces_spanmetrics_*). Only
      # requests (server spans) are considered, and only the labels below can be grouped or filtered by.
      module PromQL
        GROUP_LABELS = { endpoint: "span_name", release: "service_version", service: "service", status: "status_code" }.freeze
        SERVER_SPANS = 'span_kind="SPAN_KIND_SERVER"'.freeze

        def self.selector(service: nil, endpoint: nil, release: nil, extra: [])
          matchers = [ SERVER_SPANS, *extra ]
          matchers << "service=#{Quoting.string(service, what: 'service')}" if service
          matchers << "span_name=#{Quoting.string(endpoint, what: 'endpoint')}" if endpoint
          matchers << "service_version=#{Quoting.string(release, what: 'release')}" if release
          "{#{matchers.join(', ')}}"
        end

        # Our names (:endpoint, :release) to Prometheus label names, refusing anything else.
        def self.labels_for(group_by)
          Array(group_by).uniq.map do |name|
            GROUP_LABELS.fetch(name) { raise InvalidQuery, "cannot group by #{name.inspect}; choose from #{GROUP_LABELS.keys.inspect}" }
          end
        end

        def self.by_clause(labels)
          labels.empty? ? "" : " by (#{labels.join(', ')})"
        end

        # rate() needs a few scrape intervals of data to work with, whatever the query step is.
        def self.rate_range(step)
          "#{[ step * 2, 60 ].max.to_i}s"
        end
      end
    end
  end
end
