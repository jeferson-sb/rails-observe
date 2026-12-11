module RailsObserve
  module Toolkit
    module Adapters
      # The `metrics` and `deploys` capabilities, backed by Prometheus and the span metrics that Tempo's
      # metrics-generator writes (traces_spanmetrics_*, with a service_version label; see CONTRACT.md).
      # Metrics are about requests, meaning server spans, and are always evaluated over a window.
      class Prometheus < Base
        CAPABILITIES = %i[metrics deploys].freeze

        CALLS = "traces_spanmetrics_calls_total".freeze
        LATENCY_BUCKETS = "traces_spanmetrics_latency_bucket".freeze
        ERROR = 'status_code="STATUS_CODE_ERROR"'.freeze
        DEFAULT_STEP = 60
        DEPLOY_MIN_STEP = 15
        DEPLOY_MAX_POINTS = 900

        def initialize(client)
          @client = client
        end

        # Latency percentile of requests, in milliseconds.
        def latency(window:, step: DEFAULT_STEP, group_by: [ :endpoint ], percentile: 0.95, service: nil, endpoint: nil, release: nil)
          raise InvalidQuery, "percentile must be a number between 0 and 1, exclusive" unless percentile.is_a?(Numeric) && percentile.positive? && percentile < 1

          labels = PromQL.labels_for(group_by)
          selector = PromQL.selector(service: service, endpoint: endpoint, release: release)
          expression = "histogram_quantile(#{format('%g', percentile)}, sum by (#{[ 'le', *labels ].join(', ')}) " \
            "(rate(#{LATENCY_BUCKETS}#{selector}[#{PromQL.rate_range(step)}])))"

          series("latency_p#{(percentile * 100).round}", "ms", expression, labels, window, step, scale: 1_000)
        end

        # Share of requests that failed, from 0 to 1. Groups with no failures are reported as 0, not left out.
        def error_rate(window:, step: DEFAULT_STEP, group_by: [ :endpoint ], service: nil, endpoint: nil, release: nil)
          labels = PromQL.labels_for(group_by)
          rate = "[#{PromQL.rate_range(step)}]"
          all = "sum#{PromQL.by_clause(labels)} (rate(#{CALLS}#{PromQL.selector(service: service, endpoint: endpoint, release: release)}#{rate}))"
          failed = "sum#{PromQL.by_clause(labels)} (rate(#{CALLS}#{PromQL.selector(service: service, endpoint: endpoint, release: release, extra: [ ERROR ])}#{rate}))"

          series("error_rate", "ratio", "(#{failed} / #{all}) or (0 * #{all})", labels, window, step)
        end

        # Requests per second.
        def throughput(window:, step: DEFAULT_STEP, group_by: [ :endpoint ], service: nil, endpoint: nil, release: nil)
          labels = PromQL.labels_for(group_by)
          selector = PromQL.selector(service: service, endpoint: endpoint, release: release)
          expression = "sum#{PromQL.by_clause(labels)} (rate(#{CALLS}#{selector}[#{PromQL.rate_range(step)}]))"

          series("throughput", "req/s", expression, labels, window, step)
        end

        # Releases that served requests in the window, oldest first. A process cannot announce a deploy,
        # only that it started with some release, so a deploy is the first appearance of a release (ADR 0008).
        def list_deploys(window:, service: nil)
          step = deploy_step(window)
          selector = PromQL.selector(service: service, extra: [ 'service_version!=""' ])
          expression = "sum by (service, service_version) (#{CALLS}#{selector})"
          result = @client.query_range(expression: expression, window: window, step: step)

          deploys = Array(result.dig("data", "result")).filter_map { |raw| deploy(raw, window, step, expression) }
          deploys.sort_by(&:first_seen_at)
        end

        private
          def series(name, unit, expression, labels, window, step, scale: 1)
            result = @client.query_range(expression: expression, window: window, step: step)

            Array(result.dig("data", "result")).map do |raw|
              MetricSeries.new(name: name, labels: our_labels(raw["metric"], labels), points: points(raw["values"], scale), unit: unit, query: expression, url: nil, raw: raw)
            end
          end

          # Prometheus label names back to the toolkit's, only for the labels that were grouped on.
          def our_labels(metric, labels)
            PromQL::GROUP_LABELS.filter_map { |ours, theirs| [ ours.to_s, metric[theirs] ] if labels.include?(theirs) }.to_h
          end

          # Prometheus writes NaN and infinities as the strings "NaN", "+Inf" and "-Inf", which Float()
          # refuses; histogram_quantile returns NaN for any step with no samples.
          def points(values, scale)
            Array(values).filter_map do |timestamp, value|
              number = Float(value, exception: false)
              [ Time.at(timestamp), number * scale ] if number&.finite?
            end
          end

          # As fine as the window allows: Tempo writes span metrics every 15 s, so nothing is gained below
          # that, and the point count stays under the transport's limit. A 6 hour window gets 24 s.
          def deploy_step(window)
            [ DEPLOY_MIN_STEP, (window.duration / DEPLOY_MAX_POINTS).ceil ].max
          end

          def deploy(raw, window, step, expression)
            first = Array(raw["values"]).first or return
            first_seen = Time.at(first.first)

            Deploy.new(
              service: raw.dig("metric", "service"),
              release: raw.dig("metric", "service_version"),
              first_seen_at: first_seen,
              before_window: first_seen <= window.from + step,
              resolution_seconds: step,
              query: expression,
              url: nil,
              raw: raw
            )
          end
      end
    end
  end
end
