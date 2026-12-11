require "test_helper"

class FaultTest < ActiveSupport::TestCase
  test "faults are off by default" do
    Fault.with do
      assert_not Fault.active?(:n_plus_one)
    end
  end

  test "with turns on exactly the named faults and restores the previous state afterwards" do
    Fault.with(:slow_query) do
      assert Fault.active?(:slow_query)
      assert_not Fault.active?(:n_plus_one)
    end

    assert_nil Thread.current[:faults]
  end

  test "an unknown fault name raises with the list of known ones" do
    error = assert_raises(ArgumentError) { Fault.active?(:cosmic_rays) }

    assert_includes error.message, "unknown fault: cosmic_rays"
    assert_includes error.message, "n_plus_one"
  end

  test "the FAULTS env var turns faults on" do
    original = ENV["FAULTS"]
    ENV["FAULTS"] = "slow_checkout, coupon_crash"

    assert Fault.active?(:slow_checkout)
    assert Fault.active?(:coupon_crash)
    assert_not Fault.active?(:n_plus_one)
  ensure
    ENV["FAULTS"] = original
  end

  test "enable and disable persist to tmp/faults so a running app picks them up" do
    store = Rails.root.join("tmp/faults")
    previous = store.read if store.exist?

    Fault.enable(:n_plus_one)
    Fault.enable(:slow_query)
    Fault.disable(:n_plus_one)

    assert_equal %w[slow_query], store.read.split
    assert Fault.active?(:slow_query)
    assert_not Fault.active?(:n_plus_one)
  ensure
    previous ? store.write(previous) : store.delete
  end
end
