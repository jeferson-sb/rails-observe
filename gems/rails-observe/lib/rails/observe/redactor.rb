module Rails
  module Observe
    # Hides sensitive values in everything that leaves the app: structured events and span data. It is the one
    # place the rules live; the event subscriber and the span exporter both call it.
    #
    # What counts as sensitive:
    # * a name (a hash key, a span attribute name, or the key in `key=value` text) that contains one of the
    #   configured fragments, matched like Rails' own parameter filter: case-insensitive, anywhere in the name.
    #   The fragments are the app's `config.filter_parameters` plus the built-in ones plus any added in
    #   `config.rails_observe.redaction.keys`;
    # * email addresses (unless turned off), bearer tokens, credentials inside URLs;
    # * anything matching `config.rails_observe.redaction.patterns`;
    # * optionally, what the Logstop gem finds (phone numbers, SSNs, card numbers, ...), if the app has it and turns it on
    #   (`config.rails_observe.redaction.logstop`). It is an extra pass after the rules above, never a replacement for them.
    class Redactor
      MASK = "[redacted]".freeze
      TIMEOUT = 1.0 # seconds any one pattern may take on one string
      # Used when the app configures nothing; Rails' own default list is merged in on top of these.
      BUILT_IN_KEYS = %w[passw secret token _key authorization credential].freeze

      URL_CREDENTIALS = %r{(\w+://)[^/\s:@]+:[^/\s@]+@}
      BEARER = %r{\bBearer\s+[\w\-.~+/]+=*}i
      EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/
      # What Logstop writes, and the switches of its own that may be set; a `scrubber` lambda is not accepted.
      LOGSTOP_MASK = "[FILTERED]".freeze
      LOGSTOP_OPTIONS = %i[email phone credit_card ssn url_password ip mac].freeze
      # Not a value: `secret_token.rb:21` in a stack frame is a file name and a line number.
      SOURCE_FILE = /\.(?:rb|erb|haml|slim|rake|ru|jbuilder|builder|js|mjs|ts)\z/i

      # keys: strings, symbols or regular expressions; patterns: regular expressions; drop_attributes: span
      # attribute names that are removed outright (for data that should never leave, such as `client.address`).
      # logstop: false (default), true for Logstop's defaults, or a hash of its switches, for example `{ ip: true, phone: false }`.
      def initialize(keys: [], patterns: [], emails: true, drop_attributes: [], logstop: false)
        key_sources = (BUILT_IN_KEYS + keys).map { |key| key.is_a?(Regexp) ? key.source : Regexp.escape(key.to_s) }.uniq
        @key_pattern = Regexp.new(key_sources.join("|"), Regexp::IGNORECASE, timeout: TIMEOUT)
        @key_value = key_value_pattern(key_sources)
        @patterns = patterns.map { |pattern| Regexp.new(pattern.source, pattern.options, timeout: TIMEOUT) }
        @emails = emails
        @drop_attributes = drop_attributes.map(&:to_s)
        @logstop = logstop_options(logstop)
      end

      def sensitive_key?(name)
        @key_pattern.match?(name.to_s)
      end

      def text(value)
        cleaned = value.to_s.gsub(URL_CREDENTIALS, "\\1#{MASK}@").gsub(BEARER, "Bearer #{MASK}")
        cleaned = cleaned.gsub(@key_value) { |match| redact_pair(match, Regexp.last_match) }
        cleaned = cleaned.gsub(EMAIL, "[email]") if @emails
        cleaned = scrub_with_logstop(cleaned) if @logstop
        @patterns.reduce(cleaned) { |result, pattern| result.gsub(pattern, MASK) }
      rescue Regexp::TimeoutError
        MASK # a pattern that cannot finish is not trusted to have found everything: hide the whole text
      end

      # Any structure: a sensitive key hides its whole value, strings are cleaned, other values are left alone.
      def value(object)
        case object
        when Hash then object.to_h { |key, item| [ key, hide?(key, item) ? MASK : value(item) ] }
        when Array then object.map { |item| value(item) }
        when String then text(object)
        else object
        end
      end

      # OpenTelemetry attributes: a flat hash of strings, numbers, booleans and arrays of them.
      def attributes(hash)
        return hash unless hash

        hash.each_with_object({}) do |(name, item), result|
          next if @drop_attributes.include?(name.to_s)

          result[name] = hide?(name, item) ? MASK : value(item)
        end
      end

      private
        # Off, or the switches to pass on. The gem is loaded here, so an app that turns this on without it fails at boot, loudly,
        # rather than quietly redacting less than it was asked to.
        def logstop_options(setting)
          return nil unless setting

          options = setting == true ? {} : setting.to_h.transform_keys(&:to_sym)
          unknown = options.keys - LOGSTOP_OPTIONS
          raise ArgumentError, "unknown redaction.logstop option(s): #{unknown.join(', ')} (known: #{LOGSTOP_OPTIONS.join(', ')})" if unknown.any?

          require "logstop" unless defined?(::Logstop)
          options
        rescue LoadError
          raise ArgumentError, "config.rails_observe.redaction.logstop is on, but the logstop gem is not installed: add `gem \"logstop\"` to the Gemfile"
        end

        # Logstop writes [FILTERED]; one mask everywhere keeps the output uniform (and re-redacting a result unchanged).
        def scrub_with_logstop(text)
          ::Logstop.scrub(text, **@logstop).gsub(LOGSTOP_MASK, MASK)
        end

        def hide?(key, item)
          !item.nil? && sensitive_key?(key)
        end

        # name = value, name: value, name => value, "name": "value", 'name'='value' where the name has a sensitive
        # fragment. A name starts at the beginning of a word, so a long run of word characters is scanned once, not
        # from every position (which would make a large token slow to process).
        def key_value_pattern(sources)
          Regexp.new(
            "(?<![\\w.\\-])(?<key>[\\w.\\-]*?(?:#{sources.join('|')})[\\w.\\-]*)(?<separator>[\"']?\\s*(?:=>|=|:)\\s*)" \
            "(?<value>\\[redacted\\]|\"[^\"]*\"|'[^']*'|[^\\s\"',;&)}\\]]+)",
            Regexp::IGNORECASE, timeout: TIMEOUT
          )
        end

        def redact_pair(match, parts)
          return match if parts[:key].match?(SOURCE_FILE) || parts[:value] == MASK # a file name, or already hidden

          "#{parts[:key]}#{parts[:separator]}#{MASK}"
        end
    end
  end
end
