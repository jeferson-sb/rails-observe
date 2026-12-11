module RailsObserve
  module Evals
    class InvalidManifest < StandardError; end

    # What `bin/eval` did: one release per scenario, each booted with a fault set and given traffic, with the
    # time it served. The harness reads this to know which release to blame for which fault.
    class Manifest
      ScenarioRun = Data.define(:name, :release, :faults, :started_at, :ended_at)

      MAX_AGE_SECONDS = 6 * 3600 # the transport refuses windows longer than this
      LEAD_SECONDS = 120

      attr_reader :run_id, :service, :baseline, :scenarios

      def self.load(path)
        parse(File.read(path))
      rescue Errno::ENOENT
        raise InvalidManifest, "no manifest at #{path}"
      end

      def self.parse(json)
        data = JSON.parse(json)
        scenarios = data.fetch("scenarios").map do |entry|
          ScenarioRun.new(
            name: entry.fetch("name"), release: entry.fetch("release"), faults: entry.fetch("faults"),
            started_at: Time.iso8601(entry.fetch("started_at")), ended_at: Time.iso8601(entry.fetch("ended_at"))
          )
        end
        new(run_id: data.fetch("run_id"), service: data.fetch("service"), baseline: data.fetch("baseline"), scenarios: scenarios)
      rescue JSON::ParserError, KeyError, ArgumentError => error
        raise InvalidManifest, "unreadable manifest: #{error.message}"
      end

      def initialize(run_id:, service:, baseline:, scenarios:)
        @run_id = run_id
        @service = service
        @baseline = baseline
        @scenarios = scenarios
        raise InvalidManifest, "the baseline #{baseline.inspect} is not one of the scenarios" unless baseline_run
      end

      def baseline_run
        scenarios.find { |scenario| scenario.name == baseline }
      end

      # Scenarios to score: everything except the baseline they are compared against.
      def candidates
        scenarios - [ baseline_run ]
      end

      # From shortly before the first release started until now, so every release is inside it.
      def window(now: Time.now)
        from = scenarios.map(&:started_at).min - LEAD_SECONDS
        raise InvalidManifest, "the run is #{((now - from) / 3600).round(1)} hours old; analysis windows are limited to 6 hours, so run it again" if now - from > MAX_AGE_SECONDS

        Toolkit::Transport::TimeWindow.new(from: from, to: now)
      end
    end
  end
end
