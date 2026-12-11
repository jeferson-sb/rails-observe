module RailsObserve
  module Toolkit
    # One thing an analyzer asked a backend, precisely enough to repeat it: the operation, its filters and
    # window, and the query the adapter sent. A finding cites its evidence so a human (or a model) can check
    # the claim rather than trust it (ADR 0004).
    Evidence = Data.define(:backend, :operation, :filters, :window, :query, :url) do
      def to_h
        { backend: backend, operation: operation, filters: filters, window: { from: window.from.utc.iso8601, to: window.to.utc.iso8601 }, query: query, url: url }
      end
    end

    # A statement about the system with the numbers behind it. `claim` is a sentence stating only what the
    # data shows; `data` holds those numbers by name; `kind` is a stable symbol for programs to switch on.
    Finding = Data.define(:analyzer, :kind, :claim, :data, :evidence) do
      def to_h
        { analyzer: analyzer, kind: kind, claim: claim, data: data, evidence: evidence.map(&:to_h) }
      end
    end

    # What an analyzer found, and what it could not check (no data, too few samples, a capability missing).
    # Silence is never reported as "all fine": an empty `findings` with `limits` says why.
    Report = Data.define(:analyzer, :findings, :limits) do
      def to_h
        { analyzer: analyzer, findings: findings.map(&:to_h), limits: limits }
      end
    end
  end
end
