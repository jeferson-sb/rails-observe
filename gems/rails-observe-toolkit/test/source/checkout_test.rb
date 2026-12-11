require "test_helper"

class SourceCheckoutTest < Minitest::Test
  Source = RailsObserve::Toolkit::Source
  Unavailable = Source::Unavailable
  FILE = "app/services/place_order.rb".freeze

  def git(dir, *arguments, author: "Ana Dev")
    ok = system("git", "-C", dir, "-c", "user.name=#{author}", "-c", "user.email=#{author.downcase.tr(' ', '.')}@example.com", *arguments, out: File::NULL, err: File::NULL)
    raise "git #{arguments.join(' ')} failed" unless ok
  end

  def write(dir, path, content)
    full = File.join(dir, path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end

  def head(dir)
    IO.popen([ "git", "-C", dir, "rev-parse", "HEAD" ], &:read).strip
  end

  # A repository with two commits by two people: ten numbered lines, then line 3 changed.
  def with_repo
    Dir.mktmpdir do |dir|
      git(dir, "init", "-q")
      write(dir, FILE, (1..10).map { |number| "line #{number}" }.join("\n") + "\n")
      git(dir, "add", ".")
      git(dir, "commit", "-q", "-m", "first version", author: "Ana Dev")
      first = head(dir)
      write(dir, FILE, (1..10).map { |number| number == 3 ? "line 3 changed" : "line #{number}" }.join("\n") + "\n")
      git(dir, "commit", "-q", "-am", "fix the discount", author: "Bruno Dev")
      yield dir, first, head(dir)
    end
  end

  # ---- snippets

  def test_a_snippet_is_the_line_with_its_context_and_numbers
    with_repo do |dir, _, _|
      snippet = Source::Checkout.new(root: dir).snippet(FILE, 5, context: 2)

      assert_equal [ [ 3, "line 3 changed" ], [ 4, "line 4" ], [ 5, "line 5" ], [ 6, "line 6" ], [ 7, "line 7" ] ], snippet.lines
      assert_equal [ FILE, 5 ], [ snippet.path, snippet.line ]
    end
  end

  def test_a_snippet_stops_at_the_edges_of_the_file
    with_repo do |dir, _, _|
      checkout = Source::Checkout.new(root: dir)

      assert_equal [ 1, 2, 3 ], checkout.snippet(FILE, 1, context: 2).lines.map(&:first)
      assert_equal [ 8, 9, 10 ], checkout.snippet(FILE, 10, context: 2).lines.map(&:first)
    end
  end

  def test_a_line_past_the_end_or_a_bad_line_number_is_unavailable
    with_repo do |dir, _, _|
      checkout = Source::Checkout.new(root: dir)

      assert_includes assert_raises(Unavailable) { checkout.snippet(FILE, 99) }.message, "has 10 lines"
      [ 0, -1, "3", nil, 2.5 ].each { |bad| assert_raises(Unavailable, "expected #{bad.inspect} to be refused") { checkout.snippet(FILE, bad) } }
    end
  end

  def test_a_missing_file_is_unavailable
    with_repo do |dir, _, _|
      assert_includes assert_raises(Unavailable) { Source::Checkout.new(root: dir).snippet("app/nope.rb", 1) }.message, "not in the checkout"
    end
  end

  def test_the_source_is_read_at_the_release_commit_when_the_checkout_has_it
    with_repo do |dir, first, second|
      checkout = Source::Checkout.new(root: dir)

      old = checkout.snippet(FILE, 3, release: first, context: 0)
      current = checkout.snippet(FILE, 3, release: second, context: 0)

      assert_equal [ [ 3, "line 3" ] ], old.lines
      assert old.revision.exact?
      assert_equal first, old.revision.sha
      assert_equal [ [ 3, "line 3 changed" ] ], current.lines
    end
  end

  def test_a_short_sha_and_a_dirty_deploy_marker_are_understood
    with_repo do |dir, first, _|
      checkout = Source::Checkout.new(root: dir)

      short = checkout.revision(first[0, 7])
      dirty = checkout.revision("#{first}_uncommitted_ab12cd")

      assert_equal [ first, false ], [ short.sha, short.dirty ]
      assert_equal [ first, true ], [ dirty.sha, dirty.dirty ]
    end
  end

  def test_a_release_that_is_not_a_commit_here_falls_back_to_the_working_tree
    with_repo do |dir, _, _|
      checkout = Source::Checkout.new(root: dir)

      [ "v4-dddd444", "deadbeefdeadbeef", "dev", nil ].each do |release|
        snippet = checkout.snippet(FILE, 3, release: release, context: 0)

        refute snippet.revision.exact?, "#{release.inspect} should not resolve"
        assert_equal [ [ 3, "line 3 changed" ] ], snippet.lines
      end
    end
  end

  def test_a_file_that_did_not_exist_at_the_release_is_unavailable
    with_repo do |dir, first, _|
      write(dir, "app/models/later.rb", "class Later; end\n")
      git(dir, "add", ".")
      git(dir, "commit", "-q", "-m", "add later")

      error = assert_raises(Unavailable) { Source::Checkout.new(root: dir).snippet("app/models/later.rb", 1, release: first) }

      assert_includes error.message, "does not exist at commit"
    end
  end

  def test_a_directory_that_is_not_a_repository_still_gives_snippets
    Dir.mktmpdir do |dir|
      write(dir, FILE, "a\nb\nc\n")
      checkout = Source::Checkout.new(root: dir)

      refute checkout.repository?
      assert_equal [ [ 2, "b" ] ], checkout.snippet(FILE, 2, context: 0).lines
      assert_nil checkout.blame(FILE, 2)
      assert_equal [], checkout.history(FILE)
    end
  end

  def test_the_root_must_be_a_directory
    assert_includes assert_raises(Unavailable) { Source::Checkout.new(root: "/nonexistent/place") }.message, "not a directory"
  end

  def test_very_long_lines_are_shortened
    Dir.mktmpdir do |dir|
      write(dir, "app/models/wide.rb", "x" * 5_000)

      line = Source::Checkout.new(root: dir).snippet("app/models/wide.rb", 1).lines.first.last

      assert_operator line.length, :<=, Source::Checkout::MAX_LINE_LENGTH + 3
      assert line.end_with?("...")
    end
  end

  # ---- blame and history

  def test_blame_names_the_commit_that_last_changed_the_line
    with_repo do |dir, first, second|
      checkout = Source::Checkout.new(root: dir)

      changed = checkout.blame(FILE, 3)
      untouched = checkout.blame(FILE, 5)

      assert_equal [ second, "Bruno Dev", "fix the discount", true ], [ changed.sha, changed.author, changed.subject, changed.committed ]
      assert_equal [ first, "Ana Dev", "first version" ], [ untouched.sha, untouched.author, untouched.subject ]
      assert_kind_of Time, changed.date
    end
  end

  def test_blame_at_an_older_release_ignores_later_changes
    with_repo do |dir, first, _|
      blame = Source::Checkout.new(root: dir).blame(FILE, 3, release: first)

      assert_equal [ first, "Ana Dev" ], [ blame.sha, blame.author ]
    end
  end

  def test_blame_never_reports_an_email_address
    with_repo do |dir, _, _|
      blame = Source::Checkout.new(root: dir).blame(FILE, 3)

      refute_includes blame.to_h.values.join(" "), "@"
    end
  end

  def test_an_uncommitted_change_is_reported_as_not_committed_yet
    with_repo do |dir, _, _|
      write(dir, FILE, (1..10).map { |number| number == 5 ? "line 5 edited locally" : "line #{number}" }.join("\n") + "\n")

      blame = Source::Checkout.new(root: dir).blame(FILE, 5)

      assert_equal [ false, nil, nil ], [ blame.committed, blame.sha, blame.author ]
    end
  end

  def test_history_lists_commits_newest_first_and_respects_the_limit_and_release
    with_repo do |dir, first, second|
      checkout = Source::Checkout.new(root: dir)

      assert_equal [ second, first ], checkout.history(FILE).map(&:sha)
      assert_equal [ "fix the discount" ], checkout.history(FILE, limit: 1).map(&:subject)
      assert_equal [ first ], checkout.history(FILE, release: first).map(&:sha)
      assert_equal "Bruno Dev", checkout.history(FILE).first.author
    end
  end

  def test_a_repository_with_no_commits_has_no_blame_but_still_gives_snippets
    Dir.mktmpdir do |dir|
      git(dir, "init", "-q")
      write(dir, FILE, "a\nb\n")
      checkout = Source::Checkout.new(root: dir)

      assert_equal [ [ 1, "a" ] ], checkout.snippet(FILE, 1, context: 0).lines
      assert_nil checkout.blame(FILE, 1)
      assert_equal [], checkout.history(FILE)
    end
  end

  # The example app lives in a subdirectory of the monorepo's repository: paths in telemetry are relative to the
  # app, not to the repository root.
  def test_an_app_that_lives_in_a_subdirectory_of_the_repository_is_read_at_the_right_paths
    Dir.mktmpdir do |repo|
      git(repo, "init", "-q")
      write(repo, "examples/shop/#{FILE}", "one\ntwo\nthree\n")
      write(repo, FILE, "WRONG FILE AT THE REPOSITORY ROOT\n")
      git(repo, "add", ".")
      git(repo, "commit", "-q", "-m", "monorepo")
      sha = head(repo)
      checkout = Source::Checkout.new(root: File.join(repo, "examples/shop"))

      at_commit = checkout.snippet(FILE, 2, release: sha, context: 0)
      in_tree = checkout.snippet(FILE, 2, context: 0)

      assert_equal [ [ 2, "two" ] ], at_commit.lines
      assert_equal [ [ 2, "two" ] ], in_tree.lines
      assert_equal "monorepo", checkout.blame(FILE, 2, release: sha).subject
      assert_equal [ "monorepo" ], checkout.history(FILE, release: sha).map(&:subject)
    end
  end

  def test_head_is_the_commit_the_checkout_is_on
    with_repo do |dir, _, second|
      assert_equal second, Source::Checkout.new(root: dir).head
    end
    Dir.mktmpdir { |dir| assert_nil Source::Checkout.new(root: dir).head }
  end

  # ---- when git is not available

  class MissingGit
    def run(*)
      raise RailsObserve::Toolkit::Source::Unavailable, "git is not installed"
    end
  end

  def test_without_git_snippets_still_work_and_history_says_why_it_is_missing
    Dir.mktmpdir do |dir|
      write(dir, FILE, "a\nb\n")
      checkout = Source::Checkout.new(root: dir, git: MissingGit.new)

      assert_equal [ [ 2, "b" ] ], checkout.snippet(FILE, 2, context: 0).lines
      assert_equal "git is not installed", assert_raises(Unavailable) { checkout.blame(FILE, 1) }.message
    end
  end

  # ---- paths from telemetry are untrusted

  def test_paths_that_could_leave_the_checkout_or_name_secrets_are_refused_before_anything_is_read
    with_repo do |dir, first, _|
      checkout = Source::Checkout.new(root: dir)
      refused = [
        "../outside.rb", "app/../../outside.rb", "/etc/passwd", "/rails/app/services/place_order.rb", "app//place_order.rb", "app/./place_order.rb",
        ".env", "config/.secret.rb", ".git/config", ".git/hooks/pre-commit.rb", "config/master.key", "config/credentials.yml.enc",
        "app/models/user.rb\0.png", "-rf.rb", "app\\models\\user.rb", "", nil, 42, "a" * 400 + ".rb", "app/models/user", "db/dump.sql", "Gemfile.lock"
      ]

      refused.each do |path|
        assert_raises(Unavailable, "expected #{path.inspect} to be refused") { checkout.snippet(path, 1) }
        assert_raises(Unavailable, "expected #{path.inspect} to be refused for blame") { checkout.blame(path, 1) }
        assert_raises(Unavailable, "expected #{path.inspect} to be refused for history") { checkout.history(path, release: first) }
      end
    end
  end

  def test_a_symlink_that_points_outside_the_checkout_is_not_followed
    with_repo do |dir, _, _|
      Dir.mktmpdir do |outside|
        File.write(File.join(outside, "secret.rb"), "SECRET = 'hunter2'\n")
        File.symlink(File.join(outside, "secret.rb"), File.join(dir, "app/linked.rb"))

        error = assert_raises(Unavailable) { Source::Checkout.new(root: dir).snippet("app/linked.rb", 1) }

        assert_includes error.message, "outside the checkout"
      end
    end
  end

  def test_a_symlinked_directory_that_points_outside_is_not_followed
    with_repo do |dir, _, _|
      Dir.mktmpdir do |outside|
        File.write(File.join(outside, "x.rb"), "OUTSIDE = 1\n")
        File.symlink(outside, File.join(dir, "app/escape"))

        assert_raises(Unavailable) { Source::Checkout.new(root: dir).snippet("app/escape/x.rb", 1) }
      end
    end
  end

  def test_a_release_that_looks_like_a_git_option_is_never_passed_to_git
    with_repo do |dir, _, _|
      checkout = Source::Checkout.new(root: dir)
      hostile = [ "--output=/tmp/pwned", "HEAD; rm -rf /", "$(whoami)", "-n1", "../../x" ]

      hostile.each do |release|
        revision = checkout.revision(release)

        refute revision.exact?, "#{release.inspect} must not resolve"
        assert_equal [ [ 3, "line 3 changed" ] ], checkout.snippet(FILE, 3, release: release, context: 0).lines
      end
      refute File.exist?("/tmp/pwned")
    end
  end

  def test_git_only_runs_the_read_only_commands_it_was_built_for
    git = Source::Git.new(root: Dir.tmpdir)

    %w[push checkout config reset clean add commit fetch clone gc].each do |command|
      assert_raises(ArgumentError, "git #{command} must not be runnable") { git.run(command) }
    end
  end
end
