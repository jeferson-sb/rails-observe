module RailsObserve
  module Toolkit
    module Analyzers
      # Explains what is going wrong in failed requests: it groups the exceptions recorded on their traces,
      # works out the frame in the app's own code where each one starts, and, given a checkout of the app,
      # shows that code, who last changed it and the file's recent history. The code is read at the commit the
      # release names when the checkout has it, and the report says when it had to settle for the working tree.
      class ExplainExceptions
        include Support

        NAME = "explain_exceptions".freeze
        FINGERPRINT_ATTRIBUTE = "rails_observe.exception.fingerprint".freeze
        MAX_CALL_PATH = 6
        HISTORY_LIMIT = 3
        SCRUB_NOTE = "Exception messages are cleaned of emails, tokens and obvious credentials, but that is pattern matching, not a guarantee.".freeze

        Frame = Data.define(:kind, :path, :line, :label, :package)
        # One exception seen once. `ref` identifies the request or event it was seen in (a trace id, for traces), so the same request
        # is counted once; `trace_id` is set when there is a trace to look at.
        # `http_status` is the status Rails answers a request with for this exception (404 for a RecordNotFound), when the source says.
        Occurrence = Data.define(:type, :message, :frames, :fingerprint, :ref, :trace_id, :release, :stats, :http_status) do
          def initialize(stats: nil, http_status: nil, **rest)
            super(stats: stats, http_status: http_status, **rest)
          end
        end

        # Where the occurrences came from, for the words of a report: what was examined and what carries the release.
        Origin = Data.define(:examined_unit, :carrier)
        TRACES = Origin.new(examined_unit: "failed request(s) examined", carrier: "traces")
        LOGS = Origin.new(examined_unit: "exception event(s) examined", carrier: "log events")
        SENTRY = Origin.new(examined_unit: "Sentry issue(s) examined", carrier: "Sentry events")

        # "/path/file.rb:43:in 'Klass#method'" on the first line, "\tfrom /path/file.rb:20:in ..." after it.
        FRAME_LINE = /\A\s*(?:from )?(?<path>\S+?):(?<line>\d+)(?::in [`'](?<label>[^']*)')?/
        GEM_PATH = %r{/gems/(?<package>[^/]+?-\d[^/]*)/(?<path>.+)\z}

        # traces: for exceptions recorded on failed requests; logs: for the gem's `exception.reported` events. Either, or both.
        def initialize(traces: nil, logs: nil, errors: nil, source: nil, path_prefix: "/rails")
          @sampler = traces && TraceSample.new(traces: traces)
          @traces = traces
          @logs = logs
          require_capability!(logs, :logs) if logs
          @errors = errors
          require_capability!(errors, :errors) if errors
          @source = source
          @prefix = "#{path_prefix.to_s.chomp('/')}/"
        end

        def for_trace(trace)
          require_backend!(@traces, "traces")
          root = trace.root
          window = Transport::TimeWindow.new(from: root.start_time, to: [ root.end_time, root.start_time + 0.001 ].max)
          occurrences = trace_occurrences([ trace ])
          evidence = [ evidence_for(@traces, "get_trace", window, { trace_id: trace.id }, query: nil, url: trace.url) ]
          analyze(occurrences, examined: 1, origin: TRACES, evidence: evidence, notes: no_exception_notes(1, occurrences), limit: 5)
        end

        # Failed requests (server spans with an error status), most frequent exception first.
        def for_endpoint(window:, service: nil, endpoint: nil, release: nil, sample: 10, limit: 5)
          require_backend!(@traces, "traces")
          fetched = @sampler.fetch(window: window, sample: sample, service: service, endpoint: endpoint, release: release, errors_only: true)
          return Report.new(analyzer: NAME, findings: [], limits: fetched.limits) if fetched.traces.empty?

          occurrences = trace_occurrences(fetched.traces)
          notes = fetched.limits + no_exception_notes(fetched.traces.size, occurrences)
          analyze(occurrences, examined: fetched.traces.size, origin: TRACES, evidence: fetched.evidence, notes: notes, limit: limit)
        end

        # The same analysis over the gem's `exception.reported` events in the logs, newest first. Each event already carries the
        # exception class, message, fingerprint and structured frames, so nothing has to be parsed. Handled errors and job errors
        # show up here even when no failed request has a trace.
        def for_logs(window:, service:, release: nil, sample: 100, limit: 5)
          require_backend!(@logs, "logs")
          events = @logs.search_logs(window: window, service: service, release: release, event: "exception.reported", limit: sample)
          evidence = [ evidence_for(@logs, "search_logs", window, { service: service, release: release, event: "exception.reported" }, query: events.first&.query) ]
          notes = []
          notes << "No exception.reported events were found in the window." if events.empty?
          notes << "Only the newest #{sample} events were read; older exceptions in the window are not counted." if events.size >= sample
          return Report.new(analyzer: NAME, findings: [], limits: notes) if events.empty?

          analyze(log_occurrences(events), examined: events.size, origin: LOGS, evidence: evidence, notes: notes, limit: limit)
        end

        # The same analysis over an error tracker's issues (Sentry): the most frequent unresolved issues with events in the window, each with
        # the stack of its latest event. The tracker has already grouped them, so each issue is one finding, with its own counts.
        def for_issues(window:, release: nil, sample: 5, limit: 5)
          require_backend!(@errors, "errors")
          issues = @errors.list_issues(window: window, release: release, limit: sample)
          evidence = [ evidence_for(@errors, "list_issues", window, { release: release }, query: issues.first&.query) ]
          notes = []
          notes << "No unresolved issues had events in the window." if issues.empty?
          notes << "Only the #{sample} most frequent issues were read; there may be more." if issues.size >= sample
          occurrences, missing = issue_occurrences(issues, window, evidence)
          notes << "#{missing} issue(s) had no event that could be fetched." if missing.positive?
          return Report.new(analyzer: NAME, findings: [], limits: notes) if occurrences.empty?

          analyze(occurrences, examined: issues.size, origin: SENTRY, evidence: evidence, notes: notes, limit: limit)
        end

        private
          def no_exception_notes(traces_examined, occurrences)
            return [] unless occurrences.empty?

            [ "None of the #{traces_examined} failed request(s) recorded an exception event; the failure may be a handled error response." ]
          end

          def require_backend!(adapter, name)
            raise Unsupported, "this needs the #{name} capability, and no #{name} backend is configured" unless adapter
          end

          def analyze(occurrences, examined:, origin:, evidence:, notes:, limit:)
            source_notes = []
            groups = occurrences.group_by(&:fingerprint).values.sort_by { |group| [ client_error?(group) ? 1 : 0, -group.map(&:ref).uniq.size ] }.first(limit)
            findings = groups.map { |group| finding(group, examined, origin, evidence, source_notes) }
            source_notes << "No source checkout is configured (source_root), so code context and blame are not shown." if @source.nil? && findings.any?

            Report.new(analyzer: NAME, findings: findings, limits: notes + source_notes.uniq + [ SCRUB_NOTE ])
          end

          # Server faults before client errors: an exception that Rails answers with a 4xx every time it happens (a RecordNotFound
          # for a page that does not exist) is the app working as designed, however often it occurs. One 5xx in the group, or no
          # status at all (an older gem, a job, Sentry), and it ranks as a fault.
          def client_error?(group)
            group.all? { |occurrence| occurrence.http_status&.between?(400, 499) }
          end

          def trace_occurrences(traces)
            traces.flat_map { |trace| occurrences_in(trace) }
          end

          # One occurrence per issue: its latest event gives the stack, the issue itself the counts.
          def issue_occurrences(issues, window, evidence)
            missing = 0
            occurrences = issues.filter_map do |issue|
              event = @errors.get_event(issue_id: issue.id)
              evidence << evidence_for(@errors, "get_event", window, { issue_id: issue.id }, query: nil, url: issue.url)
              frames = event.frames.map { |frame| tracker_frame(frame) }
              Occurrence.new(
                type: event.exception_class.empty? ? issue.title.to_s : event.exception_class, message: event.message.to_s, frames: frames, fingerprint: fingerprint(event.exception_class, frames),
                ref: issue.id, trace_id: event.trace_id, release: event.release,
                stats: { issue: issue.short_id, events: issue.event_count, users: issue.user_count, first_seen: issue.first_seen&.iso8601, last_seen: issue.last_seen&.iso8601, issue_url: issue.url }
              )
            rescue Transport::NotFound
              missing += 1
              nil
            end
            [ occurrences, missing ]
          end

          # The tracker says which frames are the app's own; paths are relative to the project root, or absolute inside the container.
          def tracker_frame(frame)
            path = frame[:path].to_s
            path = path.delete_prefix(@prefix) if frame[:in_app]
            Frame.new(kind: frame[:in_app] ? :app : :gem, path: path, line: frame[:line].to_i, label: frame[:label], package: nil)
          end

          def log_occurrences(events)
            events.map do |event|
              attributes = event.attributes
              frames = Array(attributes["frames"]).filter_map { |frame| frame_from(frame) }
              type = attributes["exception_class"].to_s
              Occurrence.new(
                type: type, message: attributes["message"].to_s, frames: frames, fingerprint: attributes["fingerprint"] || fingerprint(type, frames),
                ref: event.trace_id || "event-#{event.time.to_f}", trace_id: event.trace_id, release: event.release,
                http_status: Integer(attributes["http_status"], exception: false)
              )
            end
          end

          # The gem classifies frames itself, with paths relative to the app, so unlike a stack's text there is nothing to guess.
          def frame_from(frame)
            return unless frame.is_a?(Hash) && frame["path"]

            Frame.new(kind: frame["kind"].to_s.to_sym, path: frame["path"].to_s, line: frame["line"].to_i, label: frame["label"], package: frame["package"])
          end

          # One occurrence per distinct exception in a trace: the same exception is recorded on every span it
          # passes through, so spans carrying the gem's fingerprint come first and the rest are duplicates.
          def occurrences_in(trace)
            spans = trace.spans.select { |span| span.events.any? { |event| event.name == "exception" } }
            spans = spans.sort_by { |span| span.attributes.key?(FINGERPRINT_ATTRIBUTE) ? 0 : 1 }
            spans.flat_map { |span| span.events.select { |event| event.name == "exception" }.map { |event| occurrence(trace, span, event) } }
              .uniq { |occurrence| [ occurrence.type, occurrence.message, occurrence.frames.first(2) ] }
          end

          def occurrence(trace, span, event)
            frames = parse_frames(event.attributes["exception.stacktrace"])
            type = event.attributes["exception.type"].to_s
            Occurrence.new(
              type: type, message: event.attributes["exception.message"].to_s, frames: frames, release: span.release || trace.root.release,
              fingerprint: span.attributes[FINGERPRINT_ATTRIBUTE] || fingerprint(type, frames), ref: trace.id, trace_id: trace.id,
              http_status: response_status(trace)
            )
          end

          # The status the request ended with, from the server span (OpenTelemetry's current and older attribute names).
          def response_status(trace)
            attributes = trace.root.attributes
            Integer(attributes["http.response.status_code"] || attributes["http.status_code"], exception: false)
          end

          # The same recipe as the in-app gem (see its CONTRACT.md): class, top frame path and label.
          def fingerprint(type, frames)
            top = top_frame(frames)
            Digest::SHA1.hexdigest([ type, top&.path, top&.label ].join("|"))[0, 16]
          end

          def top_frame(frames)
            frames.find { |frame| frame.kind == :app } || frames.first
          end

          def parse_frames(text)
            text.to_s.lines.filter_map do |line|
              match = FRAME_LINE.match(line)
              classify(match[:path], match[:line].to_i, match[:label]) if match
            end
          end

          def classify(path, line, label)
            gem = GEM_PATH.match(path)
            return Frame.new(kind: :gem, path: gem[:path], line: line, label: label, package: gem[:package]) if gem
            return Frame.new(kind: :app, path: path.delete_prefix(@prefix), line: line, label: label, package: nil) if path.start_with?(@prefix)

            Frame.new(kind: :ruby, path: path, line: line, label: label, package: nil)
          end

          def finding(group, examined, origin, evidence, source_notes)
            first = group.first
            top = top_frame(first.frames)
            affected = group.map(&:ref).uniq.size
            trace_ids = group.filter_map(&:trace_id).uniq
            release = group.map(&:release).compact.tally.max_by(&:last)&.first
            message = Scrub.text(first.message)
            status = group.filter_map(&:http_status).tally.max_by(&:last)&.first
            code = top&.kind == :app ? source_context(top, release, origin, source_notes) : {}

            Finding.new(
              analyzer: NAME, kind: :exception, claim: claim(first, message, top, affected, examined, origin, release, first.stats, client_error?(group) ? status : nil),
              data: {
                exception_class: first.type, message: message, fingerprint: first.fingerprint, release: release, http_status: status,
                requests_affected: affected, requests_examined: examined, trace_ids: trace_ids,
                top_frame: top && { kind: top.kind, path: top.path, line: top.line, label: top.label },
                call_path: first.frames.select { |frame| frame.kind == :app }.first(MAX_CALL_PATH).map { |frame| "#{frame.path}:#{frame.line} #{frame.label}" }
              }.merge(first.stats ? { tracker: first.stats } : {}).merge(code),
              evidence: evidence
            )
          end

          def claim(first, message, top, affected, examined, origin, release, stats, client_error_status)
            where = top ? " in #{top.label || 'unknown'} (#{top.kind == :app ? top.path : "#{top.package || top.kind}: #{top.path}"}:#{top.line})" : ""
            version = release ? ", release #{release}" : ""
            answered = client_error_status ? ", answered with HTTP #{client_error_status} (a client error)" : ""
            "#{first.type} #{message.inspect} raised#{where}, in #{affected} of #{examined} #{origin.examined_unit}#{version}#{tracker_counts(stats)}#{answered}."
          end

          # An error tracker keeps its own counts, which say more than the few events read here.
          def tracker_counts(stats)
            return "" unless stats

            ", #{stats[:issue]}: #{stats[:events]} event(s) for #{stats[:users]} user(s), last seen #{stats[:last_seen]}"
          end

          # The code at the top app frame, its blame and recent history, each optional: anything the checkout
          # cannot give becomes a note instead of an error.
          def source_context(frame, release, origin, notes)
            return {} unless @source

            context = {}
            attempt(notes, frame) do
              snippet = @source.snippet(frame.path, frame.line, release: release)
              context[:code] = snippet_data(snippet)
              notes.concat(revision_notes(snippet.revision, release, origin))
            end
            attempt(notes, frame) do
              blame = @source.blame(frame.path, frame.line, release: release)
              context[:blame] = blame_data(blame) if blame
            end
            attempt(notes, frame) { context[:recent_changes] = @source.history(frame.path, release: release, limit: HISTORY_LIMIT).map { |commit| commit_data(commit) } }
            notes << "#{frame.path}:#{frame.line}: no blame or history is available (the checkout is not a git repository, has no commits, or does not track this file)." if no_history?(context, notes, frame)
            context
          end

          # Without this note, a missing "last changed" line would read as "nobody has changed it".
          def no_history?(context, notes, frame)
            !context.key?(:blame) && notes.none? { |note| note.start_with?("#{frame.path}:#{frame.line}:") }
          end

          def attempt(notes, frame)
            yield
          rescue Source::Unavailable => error
            notes << "#{frame.path}:#{frame.line}: #{error.message}."
          end

          def snippet_data(snippet)
            {
              path: snippet.path, at: snippet.revision.exact? ? "commit #{snippet.revision.sha[0, 12]}" : "working tree",
              lines: snippet.lines.map { |number, text| { number: number, text: text, highlight: number == snippet.line } }
            }
          end

          def blame_data(blame)
            return { committed: false } unless blame.committed

            { committed: true, commit: blame.sha[0, 12], author: blame.author, date: blame.date&.iso8601, subject: Scrub.text(blame.subject, max_length: 120) }
          end

          def commit_data(commit)
            { commit: commit.sha[0, 12], author: commit.author, date: commit.date.utc.iso8601, subject: Scrub.text(commit.subject, max_length: 120) }
          end

          def revision_notes(revision, release, origin)
            return [ "The #{origin.carrier} carry no release, so the code shown is the checkout's working tree and may differ from what ran." ] if release.to_s.empty?
            return [ "Release #{release} is not a commit in the checkout, so the code, blame and history come from the checkout's working tree and may differ from what ran." ] unless revision.exact?
            return [ "Release #{release} was deployed from a modified tree; changes that were not committed are not in the code shown." ] if revision.dirty

            []
          end
      end
    end
  end
end
