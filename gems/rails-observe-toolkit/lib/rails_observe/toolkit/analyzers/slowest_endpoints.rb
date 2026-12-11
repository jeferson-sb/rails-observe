module RailsObserve
  module Toolkit
    module Analyzers
      # Ranks endpoints by how slow they typically are. "Typical" is the median of the per-step p95 over the
      # window, so one bad minute does not decide the ranking; the worst step is reported beside it.
      class SlowestEndpoints
        include Support

        NAME = "slowest_endpoints".freeze

        def initialize(metrics:)
          @metrics = metrics
          require_capability!(metrics, :metrics)
        end

        def call(window:, service: nil, release: nil, limit: 5, percentile: 0.95, step: 60)
          options = { window: window, step: step, group_by: [ :endpoint ], service: service, release: release }
          latency = @metrics.latency(percentile: percentile, **options)
          throughput = index_by_endpoint(@metrics.throughput(**options))
          failures = index_by_endpoint(@metrics.error_rate(**options))

          rows = latency.reject { |series| series.points.empty? }.map { |series| row(series, throughput, failures) }
          ranked = rows.sort_by { |row| -row[:typical_ms] }.first(limit)

          Report.new(analyzer: NAME, findings: ranked.each_with_index.map { |row, index| finding(row, index + 1, window, options, percentile) }, limits: limits(latency, rows))
        end

        private
          def index_by_endpoint(series_list)
            series_list.to_h { |series| [ series.labels["endpoint"], series ] }
          end

          def row(latency_series, throughput, failures)
            endpoint = latency_series.labels["endpoint"]
            {
              endpoint: endpoint,
              typical_ms: Stats.median(latency_series.values).round(1),
              worst_ms: latency_series.max.round(1),
              requests_per_second: throughput[endpoint] && Stats.mean(throughput[endpoint].values)&.round(3),
              error_rate: failures[endpoint] && Stats.mean(failures[endpoint].values)&.round(4),
              latency_series: latency_series, throughput_series: throughput[endpoint], error_series: failures[endpoint]
            }
          end

          def finding(row, rank, window, options, percentile)
            label = "p#{(percentile * 100).round}"
            claim = "#{row[:endpoint]} is ##{rank} slowest: typical #{label} #{format_ms(row[:typical_ms])} (worst #{format_ms(row[:worst_ms])})"
            claim += ", #{row[:requests_per_second]} requests/s" if row[:requests_per_second]
            claim += ", #{format_percent(row[:error_rate])} errors" if row[:error_rate]

            Finding.new(
              analyzer: NAME, kind: :slow_endpoint, claim: "#{claim}.",
              data: row.slice(:endpoint, :typical_ms, :worst_ms, :requests_per_second, :error_rate).merge(rank: rank, percentile: percentile),
              evidence: [ row[:latency_series], row[:throughput_series], row[:error_series] ].compact.map do |series|
                evidence_for(@metrics, series.name, window, options.slice(:service, :release).merge(endpoint: row[:endpoint]), query: series.query)
              end
            )
          end

          def limits(latency, rows)
            notes = [ "Percentiles are estimated from histogram buckets, so they are accurate to the bucket boundaries.",
                      "Only traced requests are counted." ]
            notes.unshift("No request metrics were found in the window.") if latency.empty?
            notes.unshift("Endpoints with no samples in the window are not listed.") if latency.size > rows.size
            notes
          end
      end
    end
  end
end
