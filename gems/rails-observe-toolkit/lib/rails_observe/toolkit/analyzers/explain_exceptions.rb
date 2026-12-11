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
        Occurrence = Data.define(:type, :message, :frames, :fingerprint, :trace, :release)

        # "/path/file.rb:43:in 'Klass#method'" on the first line, "\tfrom /path/file.rb:20:in ..." after it.
        FRAME_LINE = /\A\s*(?:from )?(?<path>\S+?):(?<line>\d+)(?::in [`'](?<label>[^']*)')?/
        GEM_PATH = %r{/gems/(?<package>[^/]+?-\d[^/]*)/(?<path>.+)\z}

        def initialize(traces:, source: nil, path_prefix: "/rails")
          @sampler = TraceSample.new(traces: traces)
          @traces = traces
          @source = source
          @prefix = "#{path_prefix.to_s.chomp('/')}/"
        end

        def for_trace(trace)
          root = trace.root
          window = Transport::TimeWindow.new(from: root.start_time, to: [ root.end_time, root.start_time + 0.001 ].max)
          analyze([ trace ], evidence: [ evidence_for(@traces, "get_trace", window, { trace_id: trace.id }, query: nil, url: trace.url) ], notes: [], limit: 5)
        end

        # Failed requests (server spans with an error status), most frequent exception first.
        def for_endpoint(window:, service: nil, endpoint: nil, release: nil, sample: 10, limit: 5)
          fetched = @sampler.fetch(window: window, sample: sample, service: service, endpoint: endpoint, release: release, errors_only: true)
          analyze(fetched.traces, evidence: fetched.evidence, notes: fetched.limits, limit: limit)
        end

        private
          def analyze(traces, evidence:, notes:, limit:)
            return Report.new(analyzer: NAME, findings: [], limits: notes) if traces.empty?

            occurrences = traces.flat_map { |trace| occurrences_in(trace) }
            notes += [ "None of the #{traces.size} failed request(s) recorded an exception event; the failure may be a handled error response." ] if occurrences.empty?
            source_notes = []
            groups = occurrences.group_by(&:fingerprint).values.sort_by { |group| -group.map { |occurrence| occurrence.trace.id }.uniq.size }.first(limit)
            findings = groups.map { |group| finding(group, traces.size, evidence, source_notes) }
            source_notes << "No source checkout is configured (source_root), so code context and blame are not shown." if @source.nil? && findings.any?

            Report.new(analyzer: NAME, findings: findings, limits: notes + source_notes.uniq + [ SCRUB_NOTE ])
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
              type: type, message: event.attributes["exception.message"].to_s, frames: frames, trace: trace, release: span.release || trace.root.release,
              fingerprint: span.attributes[FINGERPRINT_ATTRIBUTE] || fingerprint(type, frames)
            )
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

          def finding(group, traces_examined, evidence, source_notes)
            first = group.first
            top = top_frame(first.frames)
            trace_ids = group.map { |occurrence| occurrence.trace.id }.uniq
            release = group.map(&:release).compact.tally.max_by(&:last)&.first
            message = Scrub.text(first.message)
            code = top&.kind == :app ? source_context(top, release, source_notes) : {}

            Finding.new(
              analyzer: NAME, kind: :exception, claim: claim(first, message, top, trace_ids.size, traces_examined, release),
              data: {
                exception_class: first.type, message: message, fingerprint: first.fingerprint, release: release,
                requests_affected: trace_ids.size, requests_examined: traces_examined, trace_ids: trace_ids,
                top_frame: top && { kind: top.kind, path: top.path, line: top.line, label: top.label },
                call_path: first.frames.select { |frame| frame.kind == :app }.first(MAX_CALL_PATH).map { |frame| "#{frame.path}:#{frame.line} #{frame.label}" }
              }.merge(code),
              evidence: evidence
            )
          end

          def claim(first, message, top, affected, examined, release)
            where = top ? " in #{top.label || 'unknown'} (#{top.kind == :app ? top.path : "#{top.package || top.kind}: #{top.path}"}:#{top.line})" : ""
            version = release ? ", release #{release}" : ""
            "#{first.type} #{message.inspect} raised#{where}, in #{affected} of #{examined} failed request(s) examined#{version}."
          end

          # The code at the top app frame, its blame and recent history, each optional: anything the checkout
          # cannot give becomes a note instead of an error.
          def source_context(frame, release, notes)
            return {} unless @source

            context = {}
            attempt(notes, frame) do
              snippet = @source.snippet(frame.path, frame.line, release: release)
              context[:code] = snippet_data(snippet)
              notes.concat(revision_notes(snippet.revision, release))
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

          def revision_notes(revision, release)
            return [ "The traces carry no release, so the code shown is the checkout's working tree and may differ from what ran." ] if release.to_s.empty?
            return [ "Release #{release} is not a commit in the checkout, so the code, blame and history come from the checkout's working tree and may differ from what ran." ] unless revision.exact?
            return [ "Release #{release} was deployed from a modified tree; changes that were not committed are not in the code shown." ] if revision.dirty

            []
          end
      end
    end
  end
end
