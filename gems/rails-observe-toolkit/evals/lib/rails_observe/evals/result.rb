module RailsObserve
  module Evals
    # The outcome of one check. `inconclusive` means the data did not allow a verdict (too few samples, no
    # traces), which is not a pass: an eval that cannot run has not shown the analyzer works. `claims` keeps what
    # the analyzer said, so a failure can be read without rerunning.
    Result = Data.define(:scenario, :check, :status, :detail, :claims) do
      def pass?
        status == :pass
      end

      def fail?
        status == :fail
      end

      def inconclusive?
        status == :inconclusive
      end

      def to_h
        { scenario: scenario, check: check, status: status, detail: detail, claims: claims }
      end
    end
  end
end
