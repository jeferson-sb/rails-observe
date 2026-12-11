module RailsObserve
  module Toolkit
    module Mcp
      # Reads a tool call's arguments. A tool only accepts the arguments it declares, of the type it declares,
      # within the bounds it declares: an agent cannot pass a query, a path or an option that was not offered.
      class Arguments
        def initialize(raw, allowed:)
          @raw = raw
          unknown = raw.keys.map(&:to_sym) - allowed
          raise InvalidQuery, "unknown argument(s): #{unknown.join(', ')}; this tool accepts #{allowed.join(', ')}" if unknown.any?
        end

        def string(key, required: false)
          value = @raw[key]
          raise InvalidQuery, "#{key} is required" if required && (value.nil? || value.to_s.strip.empty?)
          return if value.nil?
          raise InvalidQuery, "#{key} must be a string" unless value.is_a?(String)

          value
        end

        def integer(key, default:, range:)
          value = @raw.fetch(key, default)
          raise InvalidQuery, "#{key} must be a whole number from #{range.min} to #{range.max}" unless value.is_a?(Integer) && range.cover?(value)

          value
        end

        def number(key, default: nil, range: nil)
          value = @raw[key]
          return default if value.nil?
          raise InvalidQuery, "#{key} must be a number" unless value.is_a?(Numeric)
          raise InvalidQuery, "#{key} must be between #{range.min} and #{range.max}" if range && !range.cover?(value)

          value
        end
      end
    end
  end
end
