require "test_helper"
require "tmpdir"

class RailsObserve::Events::DestinationTest < ActiveSupport::TestCase
  test "nil means events go nowhere" do
    assert_nil RailsObserve::Events::Destination.open(build_config(event_destination: nil))
  end

  test ":stdout returns standard output, flushed on every write" do
    io = RailsObserve::Events::Destination.open(build_config(event_destination: :stdout))

    assert_same $stdout, io
    assert io.sync
  end

  test "a path opens a file under the app root, creating its directory" do
    Dir.mktmpdir do |root|
      io = RailsObserve::Events::Destination.open(build_config(event_destination: "log/events.jsonl", source_root: root))
      io.write("line\n")

      assert_equal "line\n", File.read(File.join(root, "log/events.jsonl"))
      assert io.sync
    ensure
      io&.close
    end
  end

  test "rejects anything else" do
    assert_raises(ArgumentError) { RailsObserve::Events::Destination.open(build_config(event_destination: 42)) }
  end
end
