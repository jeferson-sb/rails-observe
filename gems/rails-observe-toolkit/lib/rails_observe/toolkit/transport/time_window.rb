module RailsObserve
  module Toolkit
    module Transport
      # The time range of a query. Every operation takes one: there is no unbounded query.
      TimeWindow = Data.define(:from, :to) do
        def self.last(seconds, now: Time.now)
          new(from: now - seconds, to: now)
        end

        def initialize(from:, to:)
          raise InvalidQuery, "a time window needs Time values" unless from.is_a?(Time) && to.is_a?(Time)
          raise InvalidQuery, "the window must start before it ends" unless from < to

          super
        end

        def duration
          to - from
        end

        def from_unix
          from.to_i
        end

        def to_unix
          to.to_i
        end
      end
    end
  end
end
