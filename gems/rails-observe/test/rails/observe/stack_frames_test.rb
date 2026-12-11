require "test_helper"

class Rails::Observe::StackFramesTest < ActiveSupport::TestCase
  def exception_with_backtrace(*lines)
    StandardError.new("boom").tap { |error| error.set_backtrace(lines) }
  end

  test "classifies app, gem and ruby frames and makes app paths relative to the root" do
    error = exception_with_backtrace(
      "/rails/app/services/place_order.rb:43:in 'PlaceOrder#discount_percent'",
      "/usr/local/bundle/ruby/3.4.0/gems/activesupport-8.1.4.1/lib/active_support/callbacks.rb:100:in 'block in run_callbacks'",
      "/usr/local/lib/ruby/3.4.0/net/http.rb:1234:in 'Net::HTTP#request'"
    )

    app, gem, ruby = Rails::Observe::StackFrames.new(root: "/rails").classify(error)

    assert_equal [ :app, "app/services/place_order.rb", 43, "PlaceOrder#discount_percent" ], [ app.kind, app.path, app.line, app.label ]
    assert_equal [ :gem, "activesupport-8.1.4.1", "lib/active_support/callbacks.rb" ], [ gem.kind, gem.package, gem.path ]
    assert_equal [ :ruby, "/usr/local/lib/ruby/3.4.0/net/http.rb" ], [ ruby.kind, ruby.path ]
  end

  test "reads the gem name and version from platform-specific gem directories" do
    error = exception_with_backtrace("/usr/local/bundle/ruby/3.4.0/gems/nokogiri-1.18.0-x86_64-linux-gnu/lib/nokogiri.rb:5:in 'parse'")

    frame = Rails::Observe::StackFrames.new(root: "/rails").classify(error).sole

    assert_equal "nokogiri-1.18.0-x86_64-linux-gnu", frame.package
  end

  test "does not treat a vendored gem path under the app root as app code" do
    error = exception_with_backtrace("/rails/vendor/bundle/ruby/3.4.0/gems/rack-3.1.8/lib/rack.rb:9:in 'call'")

    frame = Rails::Observe::StackFrames.new(root: "/rails").classify(error).sole

    assert_equal [ :gem, "rack-3.1.8" ], [ frame.kind, frame.package ]
  end

  test "uses real backtrace locations for an exception that was raised" do
    error = begin
      raise "boom"
    rescue => raised
      raised
    end

    frame = Rails::Observe::StackFrames.new(root: File.dirname(__FILE__)).classify(error).first

    assert_equal :app, frame.kind
    assert_equal "stack_frames_test.rb", frame.path
    assert_kind_of Integer, frame.line
  end

  test "returns no frames for an exception that was never raised" do
    assert_empty Rails::Observe::StackFrames.new(root: "/rails").classify(StandardError.new("never raised"))
  end

  test "keeps frames whose label is missing" do
    error = exception_with_backtrace("/rails/app/models/order.rb:7")

    frame = Rails::Observe::StackFrames.new(root: "/rails").classify(error).sole

    assert_equal [ "app/models/order.rb", 7, nil ], [ frame.path, frame.line, frame.label ]
  end
end
