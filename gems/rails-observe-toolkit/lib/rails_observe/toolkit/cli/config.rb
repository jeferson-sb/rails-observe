require "yaml"

module RailsObserve
  module Toolkit
    module Cli
      # The settings file, `.rails-observe.yml` in the working directory (or the path given with --config):
      #
      #   service: ecommerce                    # default for --service
      #   backends:
      #     tempo:
      #       url: http://localhost:3200
      #       headers_env:                      # header name => name of the environment variable holding its value
      #         X-Scope-OrgID: TEMPO_TENANT
      #     prometheus:
      #       url: http://localhost:9090
      #       headers_env:
      #         Authorization: PROMETHEUS_AUTH
      #   audit_log: tmp/rails-observe-audit.jsonl   # relative to this file
      #   max_calls: 40                         # backend calls allowed per command
      #   read_timeout: 15                      # seconds
      #   trace_url_template: "http://localhost:3001/explore?...{trace_id}"
      #   source_root: ../app                   # a checkout of the app, relative to this file: lets `explain` show code
      #   source_path_prefix: /rails            # where the app lives in production; file names in traces start with it
      #   redaction:                            # hidden in everything the toolkit prints or returns to an agent
      #     keys: [cpf, card_number]            # name fragments whose values are hidden (on top of Rails' defaults)
      #     patterns: ['\b\d{3}\.\d{3}\.\d{3}-\d{2}\b']   # extra regular expressions to hide
      #     emails: true                        # hide email addresses (default)
      #     logstop: true                       # also run the Logstop gem (install it separately); or { ip: true, phone: false }
      #     sentry:                             # optional: the errors capability
      #       organization: acme              # the organization slug
      #       project: shop                   # optional project slug
      #       token_env: SENTRY_AUTH_TOKEN    # the variable holding a token with the event:read scope
      #   llm:                                  # for `investigate` (ADR 0018); without it, nothing is ever sent to a model
      #     provider: gemini                    # any provider the ruby_llm gem knows
      #     model: gemini-flash-latest
      #     api_key_env: GEMINI_API_KEY         # the variable that holds the key, never the key
      #     allowed_services: [ecommerce]       # findings are sent to the model only for these services
      #     max_tool_calls: 12                  # per investigation (also max_rounds, max_total_tokens, max_output_tokens, timeout)
      #   memory:
      #     path: tmp/rails-observe-memory.sqlite3   # where `investigate` remembers incidents
      #
      # Secrets never go in the file: only the names of the environment variables that hold them.
      # TEMPO_URL, PROMETHEUS_URL and LOKI_URL in the environment override the URLs, so one file works on a laptop and in CI.
      class Config
        FILENAME = ".rails-observe.yml".freeze
        KEYS = %w[service backends audit_log max_calls read_timeout trace_url_template source_root source_path_prefix redaction llm memory].freeze
        LLM_KEYS = %w[provider model api_key_env api_base allowed_services max_tool_calls max_rounds max_total_tokens max_output_tokens timeout].freeze
        LLM_NUMBERS = %w[max_tool_calls max_rounds max_total_tokens max_output_tokens timeout].freeze
        MEMORY_KEYS = %w[path].freeze
        DEFAULT_MEMORY_PATH = "tmp/rails-observe-memory.sqlite3".freeze
        REDACTION_KEYS = %w[keys patterns emails logstop].freeze
        MAX_PATTERN_LENGTH = 500
        BACKENDS = %w[tempo prometheus loki sentry].freeze
        SENTRY_KEYS = %w[url organization project token_env].freeze
        DEFAULT_SENTRY_URL = "https://sentry.io".freeze
        SentryBackend = Data.define(:url, :organization, :project, :token_env)
        BACKEND_KEYS = %w[url headers_env].freeze
        URL_OVERRIDES = { "tempo" => "TEMPO_URL", "prometheus" => "PROMETHEUS_URL", "loki" => "LOKI_URL" }.freeze
        DEFAULTS = { max_calls: 40, read_timeout: 15 }.freeze

        Backend = Data.define(:url, :headers)

        # What hides sensitive values in everything the toolkit prints or returns (see Toolkit::Redaction).
        attr_reader :path, :service, :tempo, :prometheus, :loki, :sentry, :audit_log_path, :max_calls, :read_timeout, :trace_url_template, :source_root, :source_path_prefix, :redaction_policy, :llm, :memory_path

        # Reads the file if there is one. With none, the environment alone can configure the backends.
        def self.load(path: nil, env: ENV, cwd: Dir.pwd)
          file = path ? File.expand_path(path, cwd) : File.join(cwd, FILENAME)
          raise UsageError, "no configuration file at #{file}" if path && !File.file?(file)

          data = File.file?(file) ? parse(File.read(file), file) : {}
          new(data, env: env, path: (file if File.file?(file)))
        end

        def self.parse(text, file)
          data = YAML.safe_load(text) || {}
          raise UsageError, "#{file}: expected a mapping at the top level" unless data.is_a?(Hash)

          data
        rescue Psych::SyntaxError => error
          raise UsageError, "#{file}: #{error.message}"
        end

        def initialize(data, env:, path: nil)
          @path = path
          @env = env
          reject_unknown_keys(data, KEYS, "the configuration")
          @service = data["service"]
          @trace_url_template = data["trace_url_template"]
          @max_calls = integer(data, "max_calls", DEFAULTS[:max_calls])
          @read_timeout = integer(data, "read_timeout", DEFAULTS[:read_timeout])
          base = path ? File.dirname(path) : Dir.pwd
          @audit_log_path = data["audit_log"] && File.expand_path(data["audit_log"], base)
          @source_root = data["source_root"] && File.expand_path(data["source_root"], base)
          @source_path_prefix = parse_path_prefix(data)
          @redaction_policy = parse_redaction(data["redaction"])
          @llm = parse_llm(data["llm"])
          @memory_path = parse_memory_path(data["memory"], base)
          backends = data["backends"] || {}
          reject_unknown_keys(backends, BACKENDS, "backends")
          @tempo = backend("tempo", backends["tempo"], env)
          @prometheus = backend("prometheus", backends["prometheus"], env)
          @loki = backend("loki", backends["loki"], env)
          @sentry = parse_sentry(backends["sentry"])
        end

        # The Sentry request headers: a bearer token read from the environment variable the settings name. Read when Sentry is first used, so
        # every command that does not use it works without the token.
        def sentry_headers
          raise UsageError, "sentry is not configured: add backends.sentry (organization, token_env) to #{FILENAME}" unless sentry

          token = @env[sentry.token_env].to_s.strip
          raise UsageError, "environment variable #{sentry.token_env} is not set (backends.sentry.token_env in #{FILENAME}); it needs a token with the event:read scope" if token.empty?

          { "Authorization" => "Bearer #{token}" }
        end

        # The model provider's key, read from the environment variable the settings name. Only `investigate` asks for it, so
        # every other command works without one.
        def llm_api_key
          raise UsageError, "no llm settings: add an `llm:` section to #{FILENAME}" unless llm

          key = @env[llm.api_key_env].to_s.strip
          raise UsageError, "environment variable #{llm.api_key_env} is not set (llm.api_key_env in #{FILENAME})" if key.empty?

          key
        end

        private
          def parse_redaction(settings)
            settings ||= {}
            reject_unknown_keys(settings, REDACTION_KEYS, "redaction")
            emails = settings.fetch("emails", true)
            raise UsageError, "redaction.emails must be true or false" unless [ true, false ].include?(emails)

            Toolkit::Redaction::Policy.new(
              keys: string_list(settings["keys"], "redaction.keys"),
              patterns: string_list(settings["patterns"], "redaction.patterns").map { |source| compile_pattern(source) },
              emails: emails, logstop: parse_logstop(settings["logstop"])
            )
          end

          # false, true, or a mapping of Logstop's own switches to true or false.
          def parse_logstop(value)
            return false if value.nil? || value == false
            return true if value == true
            raise UsageError, "redaction.logstop must be true, false, or a mapping of Logstop's switches (#{Toolkit::Redaction::LOGSTOP_OPTIONS.join(', ')})" unless value.is_a?(Hash)

            unknown = value.keys.map(&:to_s) - Toolkit::Redaction::LOGSTOP_OPTIONS.map(&:to_s)
            raise UsageError, "unknown redaction.logstop switch(es): #{unknown.join(', ')} (known: #{Toolkit::Redaction::LOGSTOP_OPTIONS.join(', ')})" if unknown.any?
            raise UsageError, "each redaction.logstop switch must be true or false" unless value.values.all? { |item| [ true, false ].include?(item) }

            value.transform_keys(&:to_sym)
          end

          def parse_sentry(settings)
            return nil if settings.nil?

            reject_unknown_keys(settings, SENTRY_KEYS, "backends.sentry")
            organization = settings["organization"]
            raise UsageError, "backends.sentry.organization is required (the organization slug)" unless organization.is_a?(String) && organization.match?(Sentry::Client::SLUG)

            project = settings["project"]
            raise UsageError, "backends.sentry.project must be a project slug" unless project.nil? || (project.is_a?(String) && project.match?(Sentry::Client::SLUG))

            token_env = settings["token_env"]
            raise UsageError, "backends.sentry.token_env is required: the name of the environment variable that holds the token (never the token itself)" unless token_env.is_a?(String) && token_env.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)

            url = settings.fetch("url", DEFAULT_SENTRY_URL)
            raise UsageError, "backends.sentry.url must be an http(s) URL" unless url.is_a?(String) && url.match?(%r{\Ahttps?://\S+\z})

            SentryBackend.new(url: url, organization: organization, project: project, token_env: token_env)
          end

          def parse_llm(settings)
            return nil if settings.nil?

            reject_unknown_keys(settings, LLM_KEYS, "llm")
            numbers = LLM_NUMBERS.to_h { |key| [ key.to_sym, integer(settings, key, Investigation::Settings::DEFAULTS.fetch(key.to_sym)) ] }
            Investigation::Settings.new(
              provider: llm_name(settings, "provider", /\A[a-z][a-z0-9_]*\z/), model: llm_name(settings, "model", /\A[\w.:\/-]+\z/),
              api_key_env: llm_name(settings, "api_key_env", /\A[A-Za-z_][A-Za-z0-9_]*\z/), api_base: llm_api_base(settings["api_base"]),
              allowed_services: llm_services(settings["allowed_services"]), **numbers
            )
          end

          def llm_name(settings, key, pattern)
            value = settings[key]
            raise UsageError, "llm.#{key} is required" if value.nil?
            raise UsageError, "llm.#{key} #{value.inspect} is not valid" unless value.is_a?(String) && value.match?(pattern)

            value
          end

          def llm_api_base(value)
            return nil if value.nil?
            raise UsageError, "llm.api_base must be an http(s) URL" unless value.is_a?(String) && value.match?(%r{\Ahttps?://\S+\z})

            value
          end

          def llm_services(value)
            services = string_list(value, "llm.allowed_services")
            raise UsageError, "llm.allowed_services is required: list the services whose findings may be sent to the model" if services.empty?

            services
          end

          def parse_memory_path(settings, base)
            settings ||= {}
            reject_unknown_keys(settings, MEMORY_KEYS, "memory")
            path = settings.fetch("path", DEFAULT_MEMORY_PATH)
            raise UsageError, "memory.path must be a file path" unless path.is_a?(String) && !path.empty?

            File.expand_path(path, base)
          end

          def string_list(value, name)
            return [] if value.nil?
            raise UsageError, "#{name} must be a list of strings" unless value.is_a?(Array) && value.all?(String)

            value
          end

          def compile_pattern(source)
            raise UsageError, "a redaction pattern is longer than #{MAX_PATTERN_LENGTH} characters" if source.length > MAX_PATTERN_LENGTH

            Regexp.new(source)
          rescue RegexpError => error
            raise UsageError, "redaction.patterns: #{source.inspect} is not a valid regular expression (#{error.message})"
          end

          def parse_path_prefix(data)
            prefix = data.fetch("source_path_prefix", "/rails")
            raise UsageError, "source_path_prefix must be an absolute path such as /rails" unless prefix.is_a?(String) && prefix.start_with?("/")

            prefix
          end

          def integer(data, key, default)
            value = data.fetch(key, default)
            raise UsageError, "#{key} must be a positive whole number" unless value.is_a?(Integer) && value.positive?

            value
          end

          def reject_unknown_keys(hash, allowed, where)
            raise UsageError, "#{where} must be a mapping" unless hash.is_a?(Hash)

            unknown = hash.keys - allowed
            raise UsageError, "unknown key(s) in #{where}: #{unknown.join(', ')} (known: #{allowed.join(', ')})" if unknown.any?
          end

          def backend(name, settings, env)
            reject_unknown_keys(settings || {}, BACKEND_KEYS, "backends.#{name}")
            url = env[URL_OVERRIDES.fetch(name)].to_s.strip.then { |override| override.empty? ? settings&.dig("url") : override }
            return unless url

            Backend.new(url: url, headers: headers(name, settings&.dig("headers_env"), env))
          end

          # Resolves header values from the environment; a variable that is not set is an error, not an empty header.
          def headers(backend_name, mapping, env)
            return {} unless mapping
            raise UsageError, "backends.#{backend_name}.headers_env must map header names to environment variable names" unless mapping.is_a?(Hash)

            mapping.to_h do |header, variable|
              value = env[variable.to_s].to_s
              raise UsageError, "environment variable #{variable} (for the #{header} header of #{backend_name}) is not set" if value.empty?

              [ header.to_s, value ]
            end
          end
      end
    end
  end
end
