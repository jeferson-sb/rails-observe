module RailsObserve
  module Toolkit
    # A group of similar errors, as an error tracker (Sentry) reports it: what it is, how often and for how many users, and when. The
    # tracker's own grouping is kept; `query` is the request that found it, so a finding can cite it.
    Issue = Data.define(:id, :short_id, :title, :culprit, :level, :status, :platform, :event_count, :user_count, :first_seen, :last_seen, :project, :query, :url, :raw)

    # One occurrence of an issue, with its stack. `frames` are newest first (the frame that raised is first), whatever order the tracker
    # keeps them in, each `{ path:, line:, label:, in_app:, module: }`, so every source of exceptions looks the same to an analyzer.
    ErrorEvent = Data.define(:id, :issue_id, :time, :exception_class, :message, :frames, :release, :environment, :trace_id, :handled, :url, :raw)
  end
end
