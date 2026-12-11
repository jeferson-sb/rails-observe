module RailsObserve
  module Toolkit
    module Cli
      module Commands
        class Incidents < Base
          NAME = "incidents".freeze
          USAGE = "incidents [ID] [options]".freeze
          SUMMARY = "List the incidents the memory holds, newest first, or show one with its diagnosis.".freeze
          COMMON_OPTIONS = %i[service json].freeze

          private
            def add_options(parser, options)
              parser.on("--limit N", Integer, "how many to list (default 20)") { |value| options[:limit] = value }
            end

            def execute(options, arguments)
              store = context.backends.memory
              return show(store, arguments.first, options) if arguments.first

              incidents = store.recent(service: options[:service], limit: options.fetch(:limit, 20))
              options[:json] ? emit_json(incidents.map(&:to_h)) : emit_text(Formatter.incidents(incidents))
            end

            def show(store, id, options)
              incident = store.find(id) or raise UsageError, "no incident #{id.inspect} in the memory"
              options[:json] ? emit_json(incident.to_h) : emit_text(Formatter.incident(incident))
            end

            # Text is cleaned as text, but JSON is cleaned as a structure: cleaning serialized JSON as text could cut through its quoting.
            def emit_text(text)
              context.out.puts(context.config.redaction_policy.text(text))
              0
            end

            def emit_json(data)
              context.out.puts(JSON.pretty_generate(context.config.redaction_policy.value(data)))
              0
            end
        end
      end
    end
  end
end
