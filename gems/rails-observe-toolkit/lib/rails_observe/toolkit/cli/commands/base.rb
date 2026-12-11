require "optparse"

module RailsObserve
  module Toolkit
    module Cli
      # What a command needs from the app: the settings, the adapters, where to write, and the current time.
      Context = Data.define(:config, :backends, :out, :err, :now)

      module Commands
        # Common behavior: every command takes a window ending now, a service, and --json / --evidence, and turns
        # its report into text or JSON. Subclasses add their own options and implement `execute`.
        class Base
          COMMON_OPTIONS = %i[window service json evidence].freeze

          def initialize(context)
            @context = context
          end

          def run(argv)
            options = { window: "1h", json: false, evidence: false }
            parser = build_parser(options)
            arguments = parser.parse(argv)
            return print_help(parser) if options[:help]

            execute(options, arguments)
          rescue OptionParser::ParseError => error
            raise UsageError, "#{error.message}\n\n#{parser}"
          end

          def self.command_name
            self::NAME
          end

          private
            attr_reader :context

            def build_parser(options)
              OptionParser.new do |parser|
                parser.banner = "Usage: rails-observe #{self.class::USAGE}\n\n#{self.class::SUMMARY}\n\nOptions:"
                common = self.class::COMMON_OPTIONS
                parser.on("--window DURATION", "how far back to look, ending now (90s, 15m, 2h; default 1h, longest 6h)") { |value| options[:window] = value } if common.include?(:window)
                parser.on("--service NAME", "service to analyze (default: service in the settings file)") { |value| options[:service] = value } if common.include?(:service)
                parser.on("--json", "print JSON instead of text") { options[:json] = true } if common.include?(:json)
                parser.on("--evidence", "list the queries each finding cites") { options[:evidence] = true } if common.include?(:evidence)
                parser.on("-h", "--help", "show this help") { options[:help] = true }
                add_options(parser, options)
              end
            end

            def add_options(_parser, _options); end

            def print_help(parser)
              context.out.puts(parser)
              0
            end

            def analysis_window(options)
              Transport::TimeWindow.last(Duration.parse(options[:window]), now: context.now)
            end

            def service_for(options)
              options[:service] || context.config.service
            end

            def endpoint_argument(arguments)
              arguments.first or raise UsageError, "#{self.class::NAME} needs an endpoint, such as \"POST /orders\" (quote it)"
            end

            # Every report is redacted here, the one place the CLI prints one.
            def emit_report(report, options)
              report = context.config.redaction_policy.report(report)
              scope = { command: self.class::NAME, window: analysis_window(options), service: service_for(options) }
              if options[:json]
                context.out.puts(Formatter.json(result: report.to_h, **scope))
              else
                context.out.puts(Formatter.report(report, evidence: options[:evidence], **scope))
              end
              0
            end
        end
      end
    end
  end
end
