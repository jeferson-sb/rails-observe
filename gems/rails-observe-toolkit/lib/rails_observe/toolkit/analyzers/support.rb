module RailsObserve
  module Toolkit
    module Analyzers
      module Stats
        def self.median(values)
          return if values.empty?

          sorted = values.sort
          middle = sorted.size / 2
          sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
        end

        def self.mean(values)
          values.sum / values.size.to_f unless values.empty?
        end
      end

      # What every analyzer needs: a place to say which capabilities it requires, and to build evidence.
      module Support
        def require_capability!(adapter, capability)
          return if adapter.supports?(capability)

          raise Unsupported, "#{self.class.name.split('::').last} needs the #{capability} capability, which #{adapter.class.backend_name} does not offer"
        end

        def evidence_for(adapter, operation, window, filters, query:, url: nil)
          Evidence.new(backend: adapter.class.backend_name, operation: operation, filters: filters.compact, window: window, query: query, url: url)
        end

        # One decimal for values under 10 ms, whole milliseconds above that: precision beyond that is noise in a claim.
        def format_ms(value)
          value < 10 ? format("%.1f ms", value) : format("%d ms", value.round)
        end

        def format_percent(ratio)
          format("%.1f%%", ratio * 100)
        end
      end
    end
  end
end
