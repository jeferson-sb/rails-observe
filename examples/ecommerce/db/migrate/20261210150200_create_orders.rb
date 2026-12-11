class CreateOrders < ActiveRecord::Migration[8.1]
  def change
    create_table :orders do |t|
      t.string :customer_email, null: false
      t.string :status, null: false, default: "placed"
      t.integer :total_cents, null: false
      t.string :coupon_code

      t.timestamps
    end

    add_index :orders, :created_at
  end
end
