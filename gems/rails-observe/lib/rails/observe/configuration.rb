module Rails
  module Observe
    # Available as config.rails_observe in the app. Everything has a default; the values that
    # depend on the running app (service name, release, environment, root) are resolved lazily.
    class Configuration
      # What to hide in everything that leaves the app (see Redactor). The app's `config.filter_parameters` is always
      # honoured unless `use_filter_parameters` is turned off.
      #
      #   config.rails_observe.redaction.keys << "cpf"                       # more name fragments to hide, on top of filter_parameters
      #   config.rails_observe.redaction.patterns << /\b\d{3}\.\d{3}\.\d{3}-\d{2}\b/
      #   config.rails_observe.redaction.drop_attributes << "client.address" # span attributes removed outright
      #   config.rails_observe.redaction.emails = false                      # keep email addresses visible
      #   config.rails_observe.redaction.logstop = true                      # also use the Logstop gem (needs `gem "logstop"`); or { ip: true }
      RedactionSettings = Struct.new(:keys, :patterns, :emails, :drop_attributes, :use_filter_parameters, :logstop, keyword_init: true)

      attr_writer :service_name, :release, :environment, :source_root

      # The app's filter parameters, if they are not to be read from `Rails.application.config.filter_parameters`.
      attr_writer :filter_parameters

      attr_reader :redaction

      # Turn OpenTelemetry setup off if the app configures the SDK itself.
      attr_accessor :opentelemetry

      # Per-instrumentation options, keyed by instrumentation class name, merged over the defaults.
      attr_accessor :instrumentation

      # Request paths that are never traced (health checks).
      attr_accessor :untraced_endpoints

      # ActiveSupport::Notifications names that should also become spans.
      attr_accessor :notification_spans

      # Where structured events go: nil (nowhere), :stdout, or a file path relative to the app root.
      attr_accessor :event_destination

      # Detach Rails' plain-text request and job log lines, which the structured events replace.
      attr_accessor :replace_text_logs

      # Frames kept per exception event.
      attr_accessor :max_frames

      def initialize
        @opentelemetry = true
        @instrumentation = {}
        @untraced_endpoints = [ "/up" ]
        @notification_spans = []
        @event_destination = nil
        @replace_text_logs = false
        @max_frames = 25
        @redaction = RedactionSettings.new(keys: [], patterns: [], emails: true, drop_attributes: [], use_filter_parameters: true, logstop: false)
      end

      # Built on first use, after the app's initializers have set `filter_parameters` and the settings above.
      def redactor
        @redactor ||= Redactor.new(
          keys: redaction.keys + (redaction.use_filter_parameters ? filter_parameter_keys : []),
          patterns: redaction.patterns, emails: redaction.emails, drop_attributes: redaction.drop_attributes, logstop: redaction.logstop
        )
      end

      def service_name
        @service_name || ENV["OTEL_SERVICE_NAME"].presence || Rails.application.class.module_parent_name.underscore
      end

      def release
        @release ||= Release.detect(root: source_root)
      end

      def environment
        @environment || Rails.env.to_s
      end

      def source_root
        @source_root || Rails.root
      end

      private
        # Strings, symbols and regular expressions can be matched against names; procs cannot, and are skipped.
        def filter_parameter_keys
          filters = @filter_parameters || (Rails.application ? Rails.application.config.filter_parameters : [])
          filters.select { |filter| filter.is_a?(String) || filter.is_a?(Symbol) || filter.is_a?(Regexp) }
        end
    end
  end
end
