class Order < ApplicationRecord
  has_many :items, class_name: "OrderItem", dependent: :destroy

  validates :customer_email, presence: true
  validates :total_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  scope :recent, -> { order(created_at: :desc, id: :desc) }
end
