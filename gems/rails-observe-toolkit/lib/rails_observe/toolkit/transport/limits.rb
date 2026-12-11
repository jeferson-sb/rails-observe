module RailsObserve
  module Toolkit
    module Transport
      # Every bound on what one request may cost. Override with `Limits.default.with(read_timeout: 5)`.
      Limits = Data.define(
        :open_timeout,        # seconds to connect
        :read_timeout,        # seconds to wait for the backend to answer
        :max_response_bytes,  # a larger response is abandoned, not downloaded
        :retries,             # extra attempts after a connection failure or a 502/503/504
        :retry_delay,         # seconds between attempts
        :max_window,          # longest time range a query may cover, in seconds
        :max_results,         # most rows a search may ask for
        :max_points,          # most points a range query may ask for
        :max_query_length     # longest query text, in characters
      ) do
        def self.default
          new(
            open_timeout: 3,
            read_timeout: 15,
            max_response_bytes: 5_000_000,
            retries: 1,
            retry_delay: 0.25,
            max_window: 6 * 60 * 60,
            max_results: 200,
            max_points: 1_000,
            max_query_length: 4_000
          )
        end
      end
    end
  end
end
