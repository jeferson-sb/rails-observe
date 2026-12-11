module RailsObserve
  module Toolkit
    module Cli
      module Commands
        class Deploys < Base
          NAME = "deploys".freeze
          USAGE = "deploys [options]".freeze
          SUMMARY = "List the releases that served requests in the window, oldest first, with when each first appeared.".freeze
          COMMON_OPTIONS = %i[window service json].freeze

          private
            def execute(options, _arguments)
              window = analysis_window(options)
              service = service_for(options)
              deploys = context.backends.metrics.list_deploys(window: window, service: service)

              if options[:json]
                result = context.config.redaction_policy.value(deploys.map { |deploy| Formatter.deploy_hash(deploy) })
                context.out.puts(Formatter.json(command: NAME, window: window, service: service, result: result))
              else
                context.out.puts(Formatter.deploys(deploys, window: window, service: service))
              end
              0
            end
        end
      end
    end
  end
end
