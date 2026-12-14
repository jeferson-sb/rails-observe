module RailsObserve
  module Toolkit
    module Cli
      # Parses the global options, picks the command, and turns every failure into a one-line message and an
      # exit status: 0 success, 1 a backend or analysis problem, 2 a usage or configuration problem.
      class App
        EXIT_OK = 0
        EXIT_FAILURE = 1
        EXIT_USAGE = 2

        COMMANDS = [ Commands::Slow, Commands::DeployDiff, Commands::SelfTime, Commands::RepeatedQueries, Commands::Explain, Commands::Investigate, Commands::Feedback, Commands::Incidents, Commands::Deploys, Commands::Doctor, Commands::Mcp ]
          .to_h { |command| [ command::NAME, command ] }.freeze

        # backends: an object with the same interface as Backends, for tests; by default they are built from the settings.
        def initialize(env: ENV, out: $stdout, err: $stderr, cwd: Dir.pwd, now: -> { Time.now }, backends: nil)
          @env = env
          @out = out
          @err = err
          @cwd = cwd
          @now = now
          @backends = backends
        end

        def run(argv)
          arguments = argv.dup
          globals = parse_globals(arguments)
          return print_version if globals[:version]
          return print_help if globals[:help] || arguments.empty? || arguments == [ "help" ]

          name = arguments.shift
          arguments = [ "--help" ] if name == "help" && (name = arguments.shift)
          command_class = COMMANDS.fetch(name) { raise UsageError, "unknown command #{name.inspect}; run `rails-observe help` for the list" }
          command_class.new(build_context(globals)).run(arguments)
        rescue UsageError, InvalidQuery, Unsupported, DependencyMissing, NotAllowed => error
          fail_with(error, EXIT_USAGE)
        rescue InvestigationFailed => error
          fail_with(error, EXIT_FAILURE)
        rescue QueryRejected => error
          fail_with("the backend rejected the query: #{error.message}", EXIT_FAILURE, error)
        rescue Transport::BudgetExceeded => error
          fail_with("#{error.message}; raise max_calls in #{Config::FILENAME} if this is expected", EXIT_FAILURE, error)
        rescue Transport::ConnectionFailed, Transport::RequestTimeout => error
          fail_with("#{error.message}; check the backend URL and that it is running (`rails-observe doctor`)", EXIT_FAILURE, error)
        rescue Transport::Error => error
          fail_with(error, EXIT_FAILURE)
        end

        private
          def parse_globals(arguments)
            globals = {}
            OptionParser.new do |parser|
              parser.on("--config PATH", "settings file (default: ./#{Config::FILENAME})") { |value| globals[:config] = value }
              parser.on("--debug", "show backtraces for errors") { globals[:debug] = true }
              parser.on("--version", "print the version") { globals[:version] = true }
              parser.on("-h", "--help", "show this help") { globals[:help] = true }
            end.order!(arguments)
            @debug = globals[:debug] || @env["RAILS_OBSERVE_DEBUG"] == "1"
            globals
          rescue OptionParser::ParseError => error
            raise UsageError, error.message
          end

          def build_context(globals)
            config = Config.load(path: globals[:config], env: @env, cwd: @cwd)
            Context.new(config: config, backends: @backends || build_backends(config), out: @out, err: @err, now: @now.call)
          end

          def build_backends(config)
            Backends.new(config: config, budget: Transport::CallBudget.new(max_calls: config.max_calls), audit_log: Backends.audit_log_for(config))
          end

          def print_version
            @out.puts("rails-observe #{VERSION}")
            EXIT_OK
          end

          def print_help
            width = COMMANDS.keys.map(&:length).max
            @out.puts(<<~HELP)
              rails-observe #{VERSION}: read-only analysis of a Rails app's telemetry (Tempo, Prometheus, Loki and Sentry)

              Usage: rails-observe [--config PATH] COMMAND [options]

              Commands:
              #{COMMANDS.map { |name, command| "  #{name.ljust(width)}  #{command::SUMMARY}" }.join("\n")}

              Run `rails-observe COMMAND --help` for a command's options. Settings are read from ./#{Config::FILENAME};
              TEMPO_URL and PROMETHEUS_URL in the environment override its URLs. Every command only reads.
            HELP
            EXIT_OK
          end

          def fail_with(error, status, original = error)
            @err.puts("rails-observe: #{error.respond_to?(:message) ? error.message : error}")
            @err.puts(original.backtrace.first(15).join("\n")) if @debug && original.respond_to?(:backtrace) && original.backtrace
            status
          end
      end
    end
  end
end
