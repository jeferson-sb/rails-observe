class Coupon < ApplicationRecord
  validates :code, presence: true, uniqueness: true
  validates :percent_off, numericality: { only_integer: true, in: 1..100 }
end
