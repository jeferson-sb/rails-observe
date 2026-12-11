module TaxCalculator
  RATE = 0.08

  # Instrumented so the call shows up as its own span, the way a real tax-service call would.
  def self.call(taxable_cents)
    ActiveSupport::Notifications.instrument("tax_calculator.ecommerce", taxable_cents: taxable_cents) do
      # Fault slow_checkout: stands in for a third-party tax API that became slow after a release.
      sleep(0.35) if Fault.active?(:slow_checkout)

      (taxable_cents * RATE).round
    end
  end
end
