module RailsObserve
  module Toolkit
    module Cli
      module Commands
        class Investigate < Base
          NAME = "investigate".freeze
          USAGE = "investigate [QUESTION] [options]".freeze
          SUMMARY = "Have a model investigate a problem with the read-only tools and report ranked hypotheses, each citing the evidence behind it. It recommends; it changes nothing.".freeze
          MAX_QUESTION = 500

          private
            def add_options(parser, options)
              parser.on("--endpoint NAME", "an endpoint to focus on, for example \"POST /orders\"") { |value| options[:endpoint] = value }
              parser.on("--no-memory", "do not recall earlier incidents or remember this one") { options[:no_memory] = true }
            end

            def execute(options, arguments)
              service = service_for(options)
              Investigation::Investigator.check_allowed!(context.config.llm, service)
              require "rails_observe/toolkit/mcp"
              diagnosis = investigator(options).call(question: question_for(arguments, service), window: analysis_window(options), service: service, endpoint: options[:endpoint])
              context.out.puts(options[:json] ? json(diagnosis, options) : Formatter.diagnosis(diagnosis, window: analysis_window(options), evidence: options[:evidence]))
              0
            end

            def investigator(options)
              Investigation::Investigator.new(
                config: context.config, backends: context.backends, now: context.now, llm: context.backends.llm,
                store: options[:no_memory] ? nil : context.backends.memory
              )
            end

            def question_for(arguments, service)
              question = arguments.join(" ").strip
              raise UsageError, "the question is longer than #{MAX_QUESTION} characters" if question.length > MAX_QUESTION

              question.empty? ? "What is wrong with #{service} right now?" : question
            end

            def json(diagnosis, options)
              scope = { command: NAME, window: analysis_window(options), service: diagnosis.service }
              Formatter.json(result: diagnosis.to_h, **scope)
            end
        end
      end
    end
  end
end
