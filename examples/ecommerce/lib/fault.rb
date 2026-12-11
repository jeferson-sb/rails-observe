# Simulated production bugs for the rails-observe testbed. Each fault is a small, clearly
# marked branch in app code that makes one realistic failure appear on demand, so the
# toolkit has something known to find (and an eval suite can check it found the right thing).
#
# Faults are off by default. Turn them on with the FAULTS env var (comma separated), or at
# runtime without a restart with `bin/faults on <name>`, which writes tmp/faults.
# In production only the env var is honoured.
module Fault
  NAMES = %w[n_plus_one slow_query slow_checkout coupon_crash].freeze

  class << self
    def active?(name)
      enabled.include?(validate(name))
    end

    # Runs the block with exactly these faults on, ignoring ENV and tmp/faults. Meant for tests.
    def with(*names)
      previous = Thread.current[:faults]
      Thread.current[:faults] = names.map { |name| validate(name) }
      yield
    ensure
      Thread.current[:faults] = previous
    end

    def enable(name)
      write(stored | [ validate(name) ])
    end

    def disable(name)
      write(stored - [ validate(name) ])
    end

    def disable_all
      write([])
    end

    def enabled
      Thread.current[:faults] || (from_env | stored)
    end

    private
      def validate(name)
        name = name.to_s
        raise ArgumentError, "unknown fault: #{name} (known: #{NAMES.join(', ')})" unless NAMES.include?(name)

        name
      end

      def from_env
        ENV.fetch("FAULTS", "").split(",").map(&:strip)
      end

      def stored
        return [] if Rails.env.production? || !store.exist?

        store.read.split
      end

      def write(names)
        store.write(names.join("\n"))
      end

      def store
        Rails.root.join("tmp/faults")
      end
  end
end
