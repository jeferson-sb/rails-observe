module RailsObserve
  module Toolkit
    module Transport
      # Caps how many backend calls one investigation may make, across all backends. Share one
      # instance between the clients of an investigation.
      class CallBudget
        attr_reader :used

        def self.unlimited
          new(max_calls: nil)
        end

        def initialize(max_calls:)
          @max_calls = max_calls
          @used = 0
          @mutex = Mutex.new
        end

        def consume!(backend)
          @mutex.synchronize do
            raise BudgetExceeded, "call budget of #{@max_calls} spent (next call was to #{backend})" if @max_calls && @used >= @max_calls

            @used += 1
          end
        end

        def remaining
          @max_calls && (@max_calls - @used)
        end
      end
    end
  end
end
