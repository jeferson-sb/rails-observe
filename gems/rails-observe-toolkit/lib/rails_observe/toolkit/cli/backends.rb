module RailsObserve
  module Toolkit
    module Cli
      # Builds the adapters a command asks for from the configuration, sharing one call budget and one audit
      # log across them. A backend that is not configured is a usage error naming what to add.
      class Backends
        # Where backend calls are recorded: the configured file, or nowhere.
        def self.audit_log_for(config)
          config.audit_log_path ? Transport::AuditLog.to_file(config.audit_log_path) : Transport::AuditLog.null
        end

        def initialize(config:, budget:, audit_log:)
          @config = config
          @budget = budget
          @audit_log = audit_log
        end

        def metrics
          @metrics ||= Adapters::Prometheus.new(prometheus_client)
        end

        def traces
          @traces ||= Adapters::Tempo.new(tempo_client, url_template: @config.trace_url_template)
        end

        # Events from the logs (Loki), for the `logs` capability.
        def logs
          @logs ||= Adapters::Loki.new(loki_client)
        end

        # Issues and their events from an error tracker (Sentry), for the `errors` capability.
        def errors
          @errors ||= Adapters::Sentry.new(sentry_client, project: @config.sentry.project)
        end

        def sentry_client
          raise UsageError, "sentry is not configured: add backends.sentry (organization, token_env) to #{Config::FILENAME}" unless @config.sentry

          @sentry_client ||= Sentry::Client.build(
            url: @config.sentry.url, organization: @config.sentry.organization, headers: @config.sentry_headers, audit_log: @audit_log, budget: @budget,
            limits: Transport::Limits.default.with(read_timeout: @config.read_timeout)
          )
        end

        def loki_client
          @loki_client ||= Loki::Client.build(**client_options(@config.loki, "loki", "LOKI_URL"))
        end

        def tempo_client
          @tempo_client ||= Tempo::Client.build(**client_options(@config.tempo, "tempo", "TEMPO_URL"))
        end

        def prometheus_client
          @prometheus_client ||= Prometheus::Client.build(**client_options(@config.prometheus, "prometheus", "PROMETHEUS_URL"))
        end

        # The app's source checkout, or nil when no source_root is set.
        def source
          return @source if defined?(@source)

          @source = @config.source_root && Source::Checkout.new(root: @config.source_root)
        rescue Source::Unavailable => error
          raise UsageError, "#{error.message} (source_root in #{Config::FILENAME})"
        end

        # The model provider client for `investigate`; the gem is loaded only here.
        def llm
          @llm ||= begin
            require_relative "../investigation/llm/ruby_llm_client"
            Investigation::Llm::RubyLlmClient.new(settings: @config.llm, api_key: @config.llm_api_key)
          end
        end

        # The incident memory, the one thing the toolkit writes (ADR 0005).
        def memory
          @memory ||= Memory::Store.open(path: @config.memory_path, policy: @config.redaction_policy)
        end

        def tempo_configured?
          !@config.tempo.nil?
        end

        def sentry_configured?
          !@config.sentry.nil?
        end

        def loki_configured?
          !@config.loki.nil?
        end

        def prometheus_configured?
          !@config.prometheus.nil?
        end

        private
          def client_options(backend, name, variable)
            raise UsageError, "#{name} is not configured: add backends.#{name}.url to #{Config::FILENAME} or set #{variable}" unless backend

            {
              url: backend.url, headers: backend.headers, audit_log: @audit_log, budget: @budget,
              limits: Transport::Limits.default.with(read_timeout: @config.read_timeout)
            }
          end
      end
    end
  end
end
