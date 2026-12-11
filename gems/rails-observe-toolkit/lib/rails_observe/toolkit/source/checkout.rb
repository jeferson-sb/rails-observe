module RailsObserve
  module Toolkit
    module Source
      # Reads the app's source from a local checkout: the code around a line, who last changed it, and the
      # recent history of its file. When the release being investigated is a commit that the checkout has, all
      # of it is read at that commit, so it is the code that actually ran. Otherwise it reads the working tree
      # and says so: a release name such as "v4" cannot be placed in history.
      class Checkout
        Revision = Data.define(:sha, :release, :dirty) do
          def exact?
            !sha.nil?
          end
        end
        Snippet = Data.define(:path, :line, :lines, :revision)
        Blame = Data.define(:sha, :author, :date, :subject, :committed)
        Commit = Data.define(:sha, :date, :author, :subject)

        # A git SHA, as Kamal reports it, optionally marked as deployed from a dirty tree.
        RELEASE_SHA = /\A(\h{7,40})(_uncommitted_\h+)?\z/
        MAX_FILE_BYTES = 1_000_000
        MAX_LINE_LENGTH = 200

        attr_reader :root

        def initialize(root:, git: nil)
          @root = File.expand_path(root.to_s)
          raise Unavailable, "source_root #{@root} is not a directory" unless File.directory?(@root)

          @real_root = File.realpath(@root)
          @git = git || Git.new(root: @root)
        end

        def repository?
          return @repository if defined?(@repository)

          @repository = @git.run("rev-parse", "--is-inside-work-tree")&.strip == "true"
        end

        # The commit the checkout is on, or nil if it is not a repository or has no commits.
        def head
          return unless repository?

          sha = @git.run("rev-parse", "--verify", "--quiet", "HEAD")&.strip
          sha unless sha.to_s.empty?
        end

        # Where the release sits in this checkout's history, if it does.
        def revision(release)
          match = RELEASE_SHA.match(release.to_s)
          sha = match && repository? ? @git.run("rev-parse", "--verify", "--quiet", "#{match[1]}^{commit}")&.strip : nil
          Revision.new(sha: (sha unless sha.to_s.empty?), release: release, dirty: !match.nil? && !match[2].nil?)
        end

        def snippet(path, line, release: nil, context: 5)
          SafePath.check!(path)
          raise Unavailable, "line #{line.inspect} is not a line number" unless line.is_a?(Integer) && line.positive?

          revision = revision(release)
          all_lines = (revision.exact? ? lines_at(revision.sha, path) : lines_in_working_tree(path))
          raise Unavailable, "#{path} has #{all_lines.size} lines, so line #{line} does not exist there" if line > all_lines.size

          first = [ line - context, 1 ].max
          last = [ line + context, all_lines.size ].min
          Snippet.new(path: path, line: line, revision: revision, lines: (first..last).map { |number| [ number, shorten(all_lines[number - 1]) ] })
        end

        # Who last changed this line, or nil when there is no history for it (not a repository, uncommitted file).
        def blame(path, line, release: nil)
          SafePath.check!(path)
          return unless repository? && line.is_a?(Integer) && line.positive?

          revision = revision(release)
          output = @git.run("blame", "--porcelain", "-L", "#{line},#{line}", *([ revision.sha ] if revision.exact?), "--", path)
          parse_blame(output) if output
        end

        # The most recent commits that touched the file, newest first.
        def history(path, release: nil, limit: 5)
          SafePath.check!(path)
          return [] unless repository?

          revision = revision(release)
          output = @git.run("log", "-n", Integer(limit).to_s, "--format=%H%x1f%aI%x1f%an%x1f%s", *([ revision.sha ] if revision.exact?), "--", path)
          output.to_s.lines.filter_map { |entry| parse_commit(entry) }
        end

        private
          # "rev:./path" is relative to the checkout directory; plain "rev:path" would be relative to the repository
          # root, which is a different file whenever the app lives in a subdirectory (as in a monorepo).
          def lines_at(sha, path)
            content = @git.run("show", "#{sha}:./#{path}") or raise Unavailable, "#{path} does not exist at commit #{sha[0, 8]}"
            split(content)
          end

          def lines_in_working_tree(path)
            full = File.join(@root, path)
            raise Unavailable, "#{path} is not in the checkout" unless File.file?(full)
            raise Unavailable, "#{path} resolves outside the checkout" unless File.realpath(full).start_with?("#{@real_root}/")
            raise Unavailable, "#{path} is too large to read" if File.size(full) > MAX_FILE_BYTES

            split(File.read(full))
          end

          def split(content)
            content.dup.force_encoding(Encoding::UTF_8).scrub.lines.map(&:chomp)
          end

          # Long lines (minified code, embedded data) would swamp a finding.
          def shorten(line)
            line.length > MAX_LINE_LENGTH ? "#{line[0, MAX_LINE_LENGTH]}..." : line
          end

          def parse_blame(output)
            header = output.lines.first.to_s.split
            sha = header.first
            fields = output.lines.drop(1).filter_map { |entry| entry.chomp.split(" ", 2) if entry.match?(/\A[a-z-]+ /) }.to_h
            committed = !sha.to_s.match?(/\A0+\z/)
            Blame.new(
              sha: committed ? sha : nil, committed: committed,
              author: committed ? fields["author"] : nil,
              date: committed && fields["author-time"] ? Time.at(fields["author-time"].to_i).utc : nil,
              subject: committed ? fields["summary"] : nil
            )
          end

          def parse_commit(entry)
            sha, date, author, subject = entry.chomp.split("\u001f", 4)
            Commit.new(sha: sha, date: Time.iso8601(date), author: author, subject: subject) if sha && date
          end
      end
    end
  end
end
