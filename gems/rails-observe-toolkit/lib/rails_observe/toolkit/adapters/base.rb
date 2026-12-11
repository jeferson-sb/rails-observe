module RailsObserve
  module Toolkit
    module Adapters
      # Every operation an adapter may offer, by capability (ADR 0002). Analyzers ask for a capability
      # and get a clear Unsupported error, never a NoMethodError, when a backend lacks it.
      OPERATIONS = {
        traces: %i[search_traces get_trace],
        metrics: %i[latency error_rate throughput],
        deploys: %i[list_deploys],
        errors: %i[list_issues get_issue get_event],
        logs: %i[search_logs]
      }.freeze

      class Base
        def self.capabilities
          self::CAPABILITIES
        end

        def self.backend_name
          name.split("::").last.downcase
        end

        def capabilities
          self.class.capabilities
        end

        def supports?(capability)
          capabilities.include?(capability)
        end

        OPERATIONS.each_value do |operations|
          operations.each do |operation|
            define_method(operation) do |*, **|
              raise Unsupported, "#{self.class.backend_name} does not support #{operation}"
            end
          end
        end
      end
    end
  end
end
