module RailsObserve
  module Toolkit
    module Cli
      # "90s", "15m", "2h", "1d" as seconds.
      module Duration
        UNITS = { "s" => 1, "m" => 60, "h" => 3600, "d" => 86_400 }.freeze

        def self.parse(text)
          match = /\A(\d+)([smhd])\z/.match(text.to_s)
          raise UsageError, "#{text.inspect} is not a duration; use a number and a unit, such as 90s, 15m, 2h or 1d" unless match

          seconds = match[1].to_i * UNITS.fetch(match[2])
          raise UsageError, "a duration must be longer than zero" if seconds.zero?

          seconds
        end
      end
    end
  end
end
