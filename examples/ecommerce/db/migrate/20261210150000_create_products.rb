class CreateProducts < ActiveRecord::Migration[8.1]
  def change
    create_table :products do |t|
      t.string :name, null: false
      t.string :sku, null: false
      t.string :category, null: false
      t.text :description
      t.integer :price_cents, null: false

      t.timestamps
    end

    add_index :products, :sku, unique: true
    add_index :products, %i[category name]
  end
end
