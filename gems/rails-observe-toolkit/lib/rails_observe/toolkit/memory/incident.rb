module RailsObserve
  module Toolkit
    module Memory
      STATUSES = %w[proposed confirmed rejected].freeze

      # One investigation worth remembering (ADR 0005): what was asked, what the tool concluded, and what a person
      # later said about it. `signatures` are the keys recall matches on (an exception fingerprint, an endpoint).
      Incident = Data.define(:id, :service, :question, :endpoint, :release, :signatures, :summary, :diagnosis, :status, :cause, :resolution, :created_at, :updated_at) do
        def confirmed? = status == "confirmed"

        def rejected? = status == "rejected"

        def to_h
          {
            id: id, service: service, question: question, endpoint: endpoint, release: release, signatures: signatures, summary: summary,
            status: status, cause: cause, resolution: resolution, created_at: created_at, updated_at: updated_at, diagnosis: diagnosis
          }
        end
      end

      # An earlier incident that looks like the current one, and why it was matched.
      Recall = Data.define(:incident, :reason) do
        def to_h
          { reason: reason, **incident.to_h.slice(:id, :status, :summary, :cause, :resolution, :release, :created_at) }
        end
      end
    end
  end
end
