module RailsObserve
  module Toolkit
    module Cli
      module Commands
        class Feedback < Base
          NAME = "feedback".freeze
          USAGE = "feedback ID confirm|reject [options]".freeze
          SUMMARY = "Tell the incident memory whether an investigation was right, so a repeat is recognised and a ruled-out cause is not proposed again.".freeze
          COMMON_OPTIONS = %i[json].freeze
          VERDICTS = { "confirm" => "confirmed", "reject" => "rejected" }.freeze

          private
            def add_options(parser, options)
              parser.on("--cause TEXT", "what the cause turned out to be") { |value| options[:cause] = value }
              parser.on("--resolution TEXT", "how it was fixed (a commit, a PR, a change)") { |value| options[:resolution] = value }
            end

            def execute(options, arguments)
              id, verdict = arguments
              status = VERDICTS[verdict.to_s] or raise UsageError, "feedback needs an incident id and confirm or reject, for example: feedback 12 confirm --cause \"missing index\""
              incident = context.backends.memory.give_feedback(id, verdict: status, cause: options[:cause], resolution: options[:resolution])
              raise UsageError, "no incident #{id.inspect} in the memory (see `rails-observe incidents`)" unless incident

              context.out.puts(options[:json] ? JSON.pretty_generate(incident.to_h) : "Incident #{incident.id} is now #{incident.status}.")
              0
            end
        end
      end
    end
  end
end
