module RailsObserve
  # The steps the Railtie runs, kept apart from it so they can be tested and called on their own.
  module Setup
    TEXT_LOG_SUBSCRIBERS = {
      "ActionController::LogSubscriber" => :action_controller,
      "ActiveJob::LogSubscriber" => :active_job
    }.freeze

    class << self
      # Configures the OpenTelemetry SDK (when an OTLP endpoint is set) so every span carries the
      # service, release and environment, and adds SQL and app-defined spans.
      def opentelemetry(config)
        return unless config.opentelemetry && ENV["OTEL_EXPORTER_OTLP_ENDPOINT"].present?

        require "opentelemetry/sdk"
        require "opentelemetry/exporter/otlp"
        require "opentelemetry/instrumentation/all"

        OpenTelemetry::SDK.configure do |otel|
          otel.service_name = config.service_name
          otel.service_version = config.release
          otel.resource = OpenTelemetry::SDK::Resources::Resource.create(
            "deployment.environment.name" => config.environment,
            "rails_observe.contract_version" => CONTRACT_VERSION
          )
          otel.use_all(instrumentation_options(config))
          otel.add_span_processor(redacting_span_processor(config)) if otlp_only?
        end
        warn_unredacted_exporter unless otlp_only?

        subscribe_sql_spans
        subscribe_notification_spans(config.notification_spans)
      end

      # Registers the JSON event subscriber (if a destination is set), the request context
      # middleware and the exception reporter.
      def events(config, app)
        io = Events::Destination.open(config)
        Rails.event.subscribe(Events::JsonSubscriber.new(io, config)) if io
        insert_request_context(app.config.middleware)
        Rails.error.subscribe(ExceptionReporter.new(config))
      end

      # The request context needs the request id, so it goes where Rails' default stack has RequestId's successors: just before
      # Rails::Rack::Logger. Anchoring on ActionDispatch::RequestId itself fails for apps that swap it for a subclass of their own,
      # because Rails raises "No such middleware" when it builds the stack, long after this runs.
      def insert_request_context(middleware)
        middleware.insert_before Rails::Rack::Logger, Events::RequestContext
      end

      # Runs once the app is loaded: drops the text logs the events replace, and announces the
      # release this process is running (from a server process only, not consoles or rake tasks).
      def booted(config)
        detach_text_log_subscribers if config.replace_text_logs
        return unless server_process?

        Rails.event.notify("app.booted",
          service: config.service_name,
          release: config.release,
          environment: config.environment,
          hostname: Socket.gethostname,
          pid: Process.pid,
          ruby_version: RUBY_VERSION,
          rails_version: Rails.version,
          gem_version: VERSION,
          contract_version: CONTRACT_VERSION)
      end

      private
        # Registering our own processor replaces the SDK's default one, so spans are exported once, redacted.
        def redacting_span_processor(config)
          exporter = OpenTelemetry::Exporter::OTLP::Exporter.new
          OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor.new(RedactingExporter.new(exporter, config.redactor))
        end

        # Only the OTLP exporter is wrapped. If the environment picks another one, the SDK's default applies.
        def otlp_only?
          ENV.fetch("OTEL_TRACES_EXPORTER", "otlp").split(",").map(&:strip) == [ "otlp" ]
        end

        def warn_unredacted_exporter
          warn("rails-observe: OTEL_TRACES_EXPORTER=#{ENV['OTEL_TRACES_EXPORTER']} is not otlp, so spans are NOT redacted before export")
        end

        def instrumentation_options(config)
          { "OpenTelemetry::Instrumentation::Rack" => { untraced_endpoints: config.untraced_endpoints } }
            .merge(config.instrumentation)
        end

        def subscribe_sql_spans
          sql_spans = SqlSpans.new(tracer: OpenTelemetry.tracer_provider.tracer("rails-observe-sql"))
          ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
            sql_spans.record(payload: event.payload, duration_ms: event.duration)
          end
        end

        def subscribe_notification_spans(names)
          tracer = OpenTelemetry.tracer_provider.tracer("rails-observe-app")
          names.each { |name| OpenTelemetry::Instrumentation::ActiveSupport.subscribe(tracer, name) }
        end

        def detach_text_log_subscribers
          TEXT_LOG_SUBSCRIBERS.each { |class_name, namespace| class_name.safe_constantize&.detach_from(namespace) }
        end

        def server_process?
          defined?(Rails::Server) ? true : false
        end
    end
  end
end
