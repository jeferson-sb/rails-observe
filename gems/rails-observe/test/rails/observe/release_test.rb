require "test_helper"
require "tmpdir"

class Rails::Observe::ReleaseTest < ActiveSupport::TestCase
  test "reads the release from the environment, preferring RAILS_OBSERVE_RELEASE over deploy-tool variables" do
    Dir.mktmpdir do |root|
      env = { "RAILS_OBSERVE_RELEASE" => "explicit", "GIT_SHA" => "git-sha", "KAMAL_VERSION" => "kamal-sha" }

      assert_equal "explicit", Rails::Observe::Release.detect(root: root, env: env)
      assert_equal "git-sha", Rails::Observe::Release.detect(root: root, env: env.except("RAILS_OBSERVE_RELEASE"))
      assert_equal "kamal-sha", Rails::Observe::Release.detect(root: root, env: { "KAMAL_VERSION" => "kamal-sha" })
    end
  end

  test "ignores blank environment variables" do
    Dir.mktmpdir do |root|
      release = Rails::Observe::Release.detect(root: root, env: { "GIT_SHA" => "  ", "KAMAL_VERSION" => "kamal-sha" })

      assert_equal "kamal-sha", release
    end
  end

  test "falls back to a REVISION file" do
    Dir.mktmpdir do |root|
      File.write(File.join(root, "REVISION"), "from-revision-file\n")

      assert_equal "from-revision-file", Rails::Observe::Release.detect(root: root, env: {})
    end
  end

  test "falls back to the git HEAD of the app root" do
    Dir.mktmpdir do |root|
      system("git", "-C", root, "init", "-q", out: File::NULL, err: File::NULL)
      system("git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "init", out: File::NULL)
      head = IO.popen([ "git", "-C", root, "rev-parse", "HEAD" ], &:read).strip

      assert_equal head, Rails::Observe::Release.detect(root: root, env: {})
      assert_match(/\A\h{40}\z/, head)
    end
  end

  test "is unknown when nothing identifies the release" do
    Dir.mktmpdir do |root|
      assert_equal "unknown", Rails::Observe::Release.detect(root: root, env: {})
    end
  end
end
