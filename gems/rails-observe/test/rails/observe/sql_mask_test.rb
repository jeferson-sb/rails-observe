require "test_helper"

class Rails::Observe::SqlMaskTest < ActiveSupport::TestCase
  def mask(sql)
    Rails::Observe::SqlMask.call(sql)
  end

  test "replaces numeric literals with placeholders" do
    sql = 'SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = 590'

    assert_equal 'SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = ?', mask(sql)
  end

  test "replaces string literals, including ones with escaped quotes and emails" do
    assert_equal 'SELECT * FROM "users" WHERE "email" = ?', mask(%(SELECT * FROM "users" WHERE "email" = 'ana@example.com'))
    assert_equal 'SELECT * FROM "users" WHERE "name" = ?', mask(%(SELECT * FROM "users" WHERE "name" = 'O''Brien'))
    assert_equal "SELECT ? , ?", mask("SELECT 'a' , 'b'")
  end

  test "replaces decimals and negative numbers" do
    assert_equal 'SELECT * FROM "t" WHERE "price" > ? AND "delta" < ?', mask('SELECT * FROM "t" WHERE "price" > 19.99 AND "delta" < -5')
  end

  test "keeps a LIMIT but not its value" do
    assert_equal 'SELECT "products".* FROM "products" WHERE "products"."id" = ? LIMIT ?', mask('SELECT "products".* FROM "products" WHERE "products"."id" = 100027 LIMIT 1')
  end

  test "digits inside identifiers are left alone" do
    sql = 'SELECT "t1"."col_2" FROM "orders_2024" AS t1 WHERE t1.id2 = ?'

    assert_equal sql, mask(sql)
  end

  test "collapses IN lists of any length to one placeholder so equal queries look equal" do
    short = mask('SELECT * FROM "products" WHERE "id" IN (1, 2, 3)')
    long = mask('SELECT * FROM "products" WHERE "id" IN (4, 5, 6, 7, 8, 9)')

    assert_equal 'SELECT * FROM "products" WHERE "id" IN (?)', short
    assert_equal short, long
  end

  test "does not collapse the column list of an INSERT" do
    assert_equal 'INSERT INTO "orders" ("a", "b") VALUES (?, ?)', mask(%(INSERT INTO "orders" ("a", "b") VALUES (1, 'x')))
  end

  test "removes the query log comments Rails appends" do
    sql = %(SELECT "orders".* FROM "orders" LIMIT 50 /*action='index',application='Ecommerce',controller='orders'*/)

    assert_equal 'SELECT "orders".* FROM "orders" LIMIT ?', mask(sql)
  end

  test "removes line comments" do
    assert_equal "SELECT 1 FROM x".sub("1", "?"), mask("SELECT 1 FROM x -- find it by id 42\n")
  end

  test "the same query with different values masks to the same text" do
    first = mask('SELECT "o".* FROM "orders" "o" WHERE "o"."id" = 590 AND "o"."email" = \'a@x.com\'')
    second = mask('SELECT "o".* FROM "orders" "o" WHERE "o"."id" = 12 AND "o"."email" = \'b@y.org\'')

    assert_equal first, second
  end

  test "is idempotent and tolerates nil and empty input" do
    once = mask("SELECT * FROM t WHERE id = 5")

    assert_equal once, mask(once)
    assert_equal "", mask(nil)
    assert_equal "", mask("")
  end
end
