module RailsObserve
  module Toolkit
    module Transport
      # Checks a query against the limits before anything is sent, so an oversized request fails
      # fast and costs the backend nothing.
      class Validation
        def initialize(limits)
          @limits = limits
        end

        def query!(text)
          raise InvalidQuery, "the query must be a non-empty string" unless text.is_a?(String) && !text.strip.empty?
          return text if text.length <= @limits.max_query_length

          raise InvalidQuery, "the query is #{text.length} characters; the limit is #{@limits.max_query_length}"
        end

        def window!(window)
          raise InvalidQuery, "a time window is required" unless window.is_a?(TimeWindow)
          return window if window.duration <= @limits.max_window

          raise InvalidQuery, "the window covers #{window.duration.round}s; the limit is #{@limits.max_window}s"
        end

        def limit!(limit)
          return limit if limit.is_a?(Integer) && limit.between?(1, @limits.max_results)

          raise InvalidQuery, "limit must be an integer from 1 to #{@limits.max_results}"
        end

        # A range query returns one point per step across the window.
        def step!(window, step)
          raise InvalidQuery, "step must be a positive number of seconds" unless step.is_a?(Numeric) && step.positive?

          points = (window.duration / step).ceil
          return step if points <= @limits.max_points

          raise InvalidQuery, "that window and step ask for #{points} points; the limit is #{@limits.max_points}"
        end
      end
    end
  end
end
