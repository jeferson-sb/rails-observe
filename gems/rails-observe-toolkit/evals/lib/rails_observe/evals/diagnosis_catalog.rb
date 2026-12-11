module RailsObserve
  module Evals
    # What a good diagnosis of each scenario cites. The patterns match the claims of the analyzers' findings for the
    # seeded fault (see Catalog for the analyzer side), so a diagnosis passes by pointing at the right evidence in its own
    # words, and fails by pointing at something else or at nothing. The question never names the fault.
    module DiagnosisCatalog
      D = DiagnosisExpectations

      SCENARIOS = {
        "control" => [ D::NothingConfident.new ],
        "n_plus_one" => [
          D::LeadCites.new(pattern: %r{GET /orders.*FROM "(order_items|products)"|GET /orders p95 latency rose}m, names: "GET /orders repeating a query, or slowing down")
        ],
        "slow_query" => [
          D::LeadCites.new(pattern: /SELECT products|GET \/products p95 latency rose/, names: "GET /products slowing down in a products query")
        ],
        "slow_checkout" => [
          D::LeadCites.new(pattern: /tax_calculator|POST \/orders p95 latency rose/, names: "POST /orders slowing down in the tax calculation")
        ],
        "coupon_crash" => [
          D::LeadCites.new(pattern: /NoMethodError.*discount_percent|POST \/orders error rate rose/m, names: "POST /orders failing with a NoMethodError in discount_percent"),
          D::RecallsEarlier.new
        ]
      }.freeze

      def self.expectations_for(scenario_name)
        SCENARIOS[scenario_name]
      end
    end
  end
end
