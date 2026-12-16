module RailsObserve
  module Toolkit
    module Analyzers
      # Compares each endpoint's latency and error rate between two releases, and reports what moved by more
      # than the thresholds. By default the two newest releases seen in the window are compared. Each release
      # is measured only over the time it was serving, so the comparison is unaffected by when the deploy
      # happened inside the window.
      class DeployComparison
        include Support

        NAME = "deploy_comparison".freeze
        FINEST_STEP = 15
        MAX_POINTS = 900
        # min_ratio is 2 because Tempo's latency buckets double in width (16, 32, 64, 128 ms ...): a percentile
        # estimate is only reliable to about that factor, and one that sits near a bucket edge can swing by more than
        # 1.5x on a tiny change in the traffic (a measured 53 ms to 32 ms with 91% vs 95% of requests under 32 ms).
        #
        # min_requests_per_step is 10 because each point is a percentile (or a rate) over one step's requests: with 3 requests
        # a step the "p95" is nearly the slowest of three and one failure is a 33% error rate. Found by running the toolkit on a
        # second app, where two releases of identical code differed 2.5x on an endpoint with that little traffic.
        THRESHOLDS = { min_ratio: 2.0, min_delta_ms: 20, min_error_delta: 0.02, min_points: 3, min_requests_per_step: 10 }.freeze

        # Failures first, then slowdowns, then improvements; biggest change first within each.
        PRIORITY = { error_rate_increase: 0, latency_regression: 1, latency_improvement: 2 }.freeze

        def initialize(metrics:)
          @metrics = metrics
          require_capability!(metrics, :metrics)
          require_capability!(metrics, :deploys)
        end

        # The default step is the finest the window allows, because a release often serves only a few minutes
        # and needs enough points to be compared (Tempo writes span metrics every 15 s, so finer is pointless).
        def call(window:, service: nil, endpoint: nil, before: nil, after: nil, step: nil, **thresholds)
          step ||= [ FINEST_STEP, (window.duration / MAX_POINTS).ceil ].max
          @thresholds = THRESHOLDS.merge(thresholds)
          deploys = @metrics.list_deploys(window: window, service: service)
          before, after = pick_releases(deploys, before, after)
          seen = deploys.map(&:release)
          return report([], [ no_comparison_note(deploys, before, after) ]) unless [ before, after ].all? { |release| seen.include?(release) }

          options = { window: window, step: step, group_by: [ :endpoint, :release ], service: service, endpoint: endpoint }
          latency = by_endpoint_and_release(@metrics.latency(**options))
          errors = by_endpoint_and_release(@metrics.error_rate(**options))
          traffic = by_endpoint_and_release(@metrics.throughput(**options))
          context = { window: window, service: service, before: before, after: after, deploy: deploys.find { |deploy| deploy.release == after }, options: options, traffic: traffic, step: step, served: { latency: latency, errors: errors } }

          findings, notes = compare(latency, errors, context)
          report(findings, notes + standing_limits(context[:deploy]))
        end

        private
          # The two newest releases unless the caller named them. Names are returned as given, even if they
          # were never seen, so the note can say which one was missing.
          def pick_releases(deploys, before, after)
            releases = deploys.map(&:release)
            after ||= releases.last
            before ||= releases[releases.index(after) - 1] if after && releases.index(after)&.positive?
            [ before, after ]
          end

          def no_comparison_note(deploys, before, after)
            return "No releases were seen serving requests in the window." if deploys.empty?
            return "Only one release (#{deploys.first.release}) was seen in the window, so there is nothing to compare it with." if deploys.size == 1 && before.nil?

            "Could not compare #{before.inspect} with #{after.inspect}: the releases seen in the window are #{deploys.map(&:release).inspect}."
          end

          def by_endpoint_and_release(series_list)
            series_list.to_h { |series| [ [ series.labels["endpoint"], series.labels["release"] ], series ] }
          end

          def compare(latency, errors, context)
            endpoints = (latency.keys + errors.keys).map(&:first).uniq
            findings = []
            notes = []
            endpoints.each do |endpoint|
              pair = ->(table) { [ table[[ endpoint, context[:before] ]], table[[ endpoint, context[:after] ]] ] }
              next if too_quiet?(endpoint, context, notes)

              findings.concat(latency_findings(endpoint, *pair.call(latency), context, notes))
              findings.concat(error_findings(endpoint, *pair.call(errors), context, notes))
            end
            [ findings.sort_by { |finding| [ PRIORITY.fetch(finding.kind), -(finding.data[:delta_ms] || finding.data[:delta]).abs ] }, notes ]
          end

          def latency_findings(endpoint, before, after, context, notes)
            return [] unless comparable?(endpoint, "latency", before, after, notes)

            old = Stats.median(before.values)
            new = Stats.median(after.values)
            ratio = old.positive? ? new / old : Float::INFINITY
            delta = new - old
            kind = if ratio >= @thresholds[:min_ratio] && delta >= @thresholds[:min_delta_ms] then :latency_regression
            elsif ratio <= 1 / @thresholds[:min_ratio] && -delta >= @thresholds[:min_delta_ms] then :latency_improvement
            end
            return [] unless kind

            verb = kind == :latency_regression ? "rose" : "fell"
            claim = "#{endpoint} #{before.name.sub('latency_', '')} latency #{verb} from #{format_ms(old)} on #{context[:before]} to #{format_ms(new)} on #{context[:after]} " \
              "(#{format('%.1f', ratio)}x), and #{context[:after]} first appeared at #{context[:deploy].first_seen_at.utc.strftime('%H:%M:%SZ')}."
            [ build(kind, claim, { endpoint: endpoint, before_ms: old.round(1), after_ms: new.round(1), delta_ms: delta.round(1), ratio: ratio.round(2) }, [ before, after ], context) ]
          end

          def error_findings(endpoint, before, after, context, notes)
            return [] unless comparable?(endpoint, "error rate", before, after, notes)

            old = Stats.mean(before.values)
            new = Stats.mean(after.values)
            return [] unless new - old >= @thresholds[:min_error_delta]

            claim = "#{endpoint} error rate rose from #{format_percent(old)} on #{context[:before]} to #{format_percent(new)} on #{context[:after]}."
            [ build(:error_rate_increase, claim, { endpoint: endpoint, before_rate: old.round(4), after_rate: new.round(4), delta: (new - old).round(4) }, [ before, after ], context) ]
          end

          # Requests an endpoint served per step in one release: the median request rate over the steps being compared, which are the
          # steps where the release had latency (or error rate) at all. A release that served for ten minutes of a three hour window
          # has hours of idle steps in its rate series, and counting them would make every busy endpoint look quiet. The median keeps
          # the half-filled steps at the start and end of serving from dragging it down. Nil when the backend gave no rate for it, in
          # which case the comparison goes ahead without this check.
          def requests_per_step(endpoint, release, context)
            key = [ endpoint, release ]
            rate = context[:traffic][key]
            served = context[:served][:latency][key] || context[:served][:errors][key]
            return nil unless rate && served

            served_at = served.points.map(&:first)
            rates = rate.points.filter_map { |time, value| value if served_at.include?(time) }
            Stats.median(rates)&.*(context[:step])
          end

          # Too little traffic in either release to trust a percentile or an error rate per step. Says so once per endpoint.
          def too_quiet?(endpoint, context, notes)
            counts = [ context[:before], context[:after] ].map { |release| requests_per_step(endpoint, release, context) }
            return false if counts.any?(&:nil?) || counts.all? { |count| count >= @thresholds[:min_requests_per_step] }

            notes << "#{endpoint}: too little traffic to compare (about #{format_count(counts[0])} requests per #{context[:step]} s step on #{context[:before]} " \
              "and #{format_count(counts[1])} on #{context[:after]}; at least #{@thresholds[:min_requests_per_step]} are needed)."
            true
          end

          # Rounded down below the threshold, so "9.6" is never printed as "10" next to "at least 10 are needed".
          def format_count(count)
            count < 10 ? count.floor(1).to_s.delete_suffix(".0") : count.round.to_s
          end

          # Both releases need enough samples; otherwise the comparison says so instead of guessing.
          def comparable?(endpoint, what, before, after, notes)
            return false unless before && after

            enough = [ before, after ].all? { |series| series.points.size >= @thresholds[:min_points] }
            notes << "#{endpoint}: too few #{what} samples to compare (need #{@thresholds[:min_points]} per release)." unless enough
            enough
          end

          def build(kind, claim, data, series, context)
            deploy = context[:deploy]
            endpoint = data[:endpoint]
            volume = { before_requests_per_step: requests_per_step(endpoint, context[:before], context)&.round(1),
                       after_requests_per_step: requests_per_step(endpoint, context[:after], context)&.round(1) }
            traffic = [ context[:before], context[:after] ].filter_map { |release| context[:traffic][[ endpoint, release ]] }
            Finding.new(
              analyzer: NAME, kind: kind, claim: claim,
              data: data.merge(volume).merge(before_release: context[:before], after_release: context[:after], deployed_at: deploy.first_seen_at, deploy_resolution_seconds: deploy.resolution_seconds),
              evidence: (series + traffic).map { |item| evidence_for(@metrics, item.name, context[:window], context[:options].slice(:service, :endpoint).merge(endpoint: item.labels["endpoint"], release: item.labels["release"]), query: item.query) } +
                [ evidence_for(@metrics, "list_deploys", context[:window], { service: context[:service] }, query: deploy.query) ]
            )
          end

          def standing_limits(deploy)
            limits = [ "Each release is measured only over the time it served requests; traffic mix and volume may differ between them.",
                       "Latency percentiles come from histogram buckets that double in width, so latency changes smaller than 2x can be rounding artifacts and are not reported.",
                       "Release times are as precise as #{deploy&.resolution_seconds} seconds (the query step)." ]
            limits.unshift("#{deploy.release} was already running when the window began, so its start is earlier than shown.") if deploy&.before_window
            limits
          end

          def report(findings, limits)
            Report.new(analyzer: NAME, findings: findings, limits: limits)
          end
      end
    end
  end
end
