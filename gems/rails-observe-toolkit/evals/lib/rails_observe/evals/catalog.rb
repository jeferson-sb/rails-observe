module RailsObserve
  module Evals
    # What each scenario of the example app must produce. Scenario names match the ones `bin/eval` boots, and
    # each fault is in the example app's `Fault::NAMES`. Every fault is judged against the healthy baseline:
    # the deploy comparison must report that fault's effect and nothing else, so noise counts as failure.
    module Catalog
      E = Expectations

      ORDERS_STATEMENTS = [ 'FROM "order_items"', 'FROM "products"' ].freeze

      SCENARIOS = {
        # A second healthy release: any difference reported against the baseline is a false positive.
        "control" => [
          E::DeployComparison.new(expected: []),
          E::NoRepeatedQueries.new(endpoint: "GET /orders"),
          E::NoExceptions.new(endpoint: "POST /orders"),
          E::NoExceptionEvents.new
        ],
        "n_plus_one" => [
          E::DeployComparison.new(expected: [ [ :latency_regression, "GET /orders" ] ]),
          E::RepeatedQuery.new(endpoint: "GET /orders", statements: ORDERS_STATEMENTS)
        ],
        "slow_query" => [
          E::DeployComparison.new(expected: [ [ :latency_regression, "GET /products" ] ]),
          E::SelfTimeHotspot.new(endpoint: "GET /products", span_name: "SELECT products", min_share: 0.5)
        ],
        "slow_checkout" => [
          E::DeployComparison.new(expected: [ [ :latency_regression, "POST /orders" ] ]),
          E::SelfTimeHotspot.new(endpoint: "POST /orders", span_name: "tax_calculator", min_share: 0.5, min_duration_ms: 300)
        ],
        "coupon_crash" => [
          # In development a crash renders Rails' debug error page, so failing requests really are slower: measured
          # median 97 ms for failed POST /orders against 25 ms for successful ones in the same release. The latency
          # regression is a true side effect of the fault, not noise, so it is allowed here and nowhere else.
          E::DeployComparison.new(expected: [ [ :error_rate_increase, "POST /orders" ] ], allowed: [ [ :latency_regression, "POST /orders" ] ]),
          E::ExplainsException.new(
            endpoint: "POST /orders", exception_class: "NoMethodError", path: "app/services/place_order.rb",
            label: "discount_percent", code_includes: "percent_off"
          ),
          # The same crash, found in the logs by the same analyzer.
          E::ExplainsExceptionFromLogs.new(exception_class: "NoMethodError", path: "app/services/place_order.rb", label: "discount_percent", code_includes: "percent_off")
        ]
      }.freeze

      def self.expectations_for(scenario_name)
        SCENARIOS[scenario_name]
      end
    end
  end
end
