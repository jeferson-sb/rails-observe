module RailsObserve
  module Toolkit
    # The last line of defence before anything leaves the toolkit, whether printed by the CLI or returned to an AI
    # agent: one policy, applied to every report at the point it is rendered. It is configured in the settings file
    # (`redaction:`), and works on top of the in-app gem's redaction, because telemetry from older or other apps
    # may carry values, and because the toolkit also reads source code, which the gem never sees.
    #
    # The rules match the in-app gem's Redactor; the two gems share no code on purpose.
    module Redaction
      MASK = "[redacted]".freeze
      TIMEOUT = 1.0
      # Rails' own default filter list, plus the names credentials usually have.
      DEFAULT_KEYS = %w[passw email secret token _key crypt salt certificate otp ssn cvv cvc authorization credential].freeze

      URL_CREDENTIALS = %r{(\w+://)[^/\s:@]+:[^/\s@]+@}
      BEARER = %r{\bBearer\s+[\w\-.~+/]+=*}i
      EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/
      SOURCE_FILE = /\.(?:rb|erb|haml|slim|rake|ru|jbuilder|builder|js|mjs|ts)\z/i
      # What the optional Logstop gem writes, and the switches of its own that may be set (never a custom `scrubber`).
      LOGSTOP_MASK = "[FILTERED]".freeze
      LOGSTOP_OPTIONS = %i[email phone credit_card ssn url_password ip mac].freeze

      class Policy
        # keys: name fragments whose values are hidden, in addition to DEFAULT_KEYS; patterns: extra regular
        # expressions to hide; emails: whether to hide email addresses; logstop: false, true, or a hash of Logstop's switches, to run
        # the Logstop gem (installed separately) as an extra pass after these rules.
        def initialize(keys: [], patterns: [], emails: true, logstop: false)
          sources = (DEFAULT_KEYS + keys).map { |key| Regexp.escape(key.to_s) }.uniq
          @key_pattern = Regexp.new(sources.join("|"), Regexp::IGNORECASE, timeout: TIMEOUT)
          @key_value = key_value_pattern(sources)
          @patterns = patterns.map { |pattern| Regexp.new(pattern.source, pattern.options, timeout: TIMEOUT) }
          @emails = emails
          @logstop = logstop_options(logstop)
        end

        def sensitive_key?(name)
          @key_pattern.match?(name.to_s)
        end

        def text(value)
          cleaned = value.to_s.gsub(URL_CREDENTIALS, "\\1#{MASK}@").gsub(BEARER, "Bearer #{MASK}")
          cleaned = cleaned.gsub(@key_value) { |match| redact_pair(match, Regexp.last_match) }
          cleaned = cleaned.gsub(EMAIL, "[email]") if @emails
          cleaned = ::Logstop.scrub(cleaned, **@logstop).gsub(LOGSTOP_MASK, MASK) if @logstop
          @patterns.reduce(cleaned) { |result, pattern| result.gsub(pattern, MASK) }
        rescue Regexp::TimeoutError
          MASK
        end

        # Any structure: a sensitive key hides its whole value, strings are cleaned, other values are left alone.
        def value(object)
          case object
          when Hash then object.to_h { |key, item| [ key, !item.nil? && sensitive_key?(key) ? MASK : value(item) ] }
          when Array then object.map { |item| value(item) }
          when String then text(object)
          else object
          end
        end

        # A report as it may be shown: the claims, data, evidence and limits all pass through the policy.
        def report(report)
          Report.new(analyzer: report.analyzer, findings: report.findings.map { |finding| finding(finding) }, limits: report.limits.map { |limit| text(limit) })
        end

        private
          # Off, or the switches to pass on. The gem is loaded here, so turning this on without it fails at start, not silently.
          def logstop_options(setting)
            return nil unless setting

            options = setting == true ? {} : setting.to_h.transform_keys(&:to_sym)
            unknown = options.keys - LOGSTOP_OPTIONS
            raise ArgumentError, "unknown logstop option(s): #{unknown.join(', ')} (known: #{LOGSTOP_OPTIONS.join(', ')})" if unknown.any?

            require "logstop" unless defined?(::Logstop)
            options
          rescue LoadError
            raise DependencyMissing, "redaction.logstop is on, but the logstop gem is not installed: run `gem install logstop` (or add it to the toolkit's Gemfile)"
          end

          def finding(finding)
            finding.with(claim: text(finding.claim), data: value(finding.data), evidence: finding.evidence.map { |item| evidence(item) })
          end

          def evidence(item)
            item.with(filters: value(item.filters), query: item.query && text(item.query), url: item.url && text(item.url))
          end

          def key_value_pattern(sources)
            Regexp.new(
              "(?<![\\w.\\-])(?<key>[\\w.\\-]*?(?:#{sources.join('|')})[\\w.\\-]*)(?<separator>[\"']?\\s*(?:=>|=|:)\\s*)" \
              "(?<value>\\[redacted\\]|\"[^\"]*\"|'[^']*'|[^\\s\"',;&)}\\]]+)",
              Regexp::IGNORECASE, timeout: TIMEOUT
            )
          end

          def redact_pair(match, parts)
            return match if parts[:key].match?(SOURCE_FILE) || parts[:value] == MASK

            "#{parts[:key]}#{parts[:separator]}#{MASK}"
          end
      end
    end
  end
end
