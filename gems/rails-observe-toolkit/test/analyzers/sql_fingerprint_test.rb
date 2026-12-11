require "test_helper"

class SqlFingerprintTest < Minitest::Test
  Fingerprint = Toolkit::Analyzers::SqlFingerprint

  def test_queries_that_differ_only_in_values_have_the_same_fingerprint
    first = %(SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = 590 /*action='index',controller='orders'*/)
    second = %(SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = 12 /*action='index',controller='orders'*/)

    assert_equal Fingerprint.call(first), Fingerprint.call(second)
    assert_equal 'SELECT "order_items".* FROM "order_items" WHERE "order_items"."order_id" = ?', Fingerprint.call(first)
  end

  def test_masks_strings_with_escaped_quotes_and_emails
    assert_equal 'SELECT * FROM "users" WHERE "email" = ?', Fingerprint.call(%(SELECT * FROM "users" WHERE "email" = 'ana@example.com'))
    assert_equal 'SELECT * FROM "users" WHERE "name" = ?', Fingerprint.call(%(SELECT * FROM "users" WHERE "name" = 'O''Brien'))
  end

  def test_in_lists_of_any_length_collapse
    assert_equal Fingerprint.call("SELECT * FROM p WHERE id IN (1, 2)"), Fingerprint.call("SELECT * FROM p WHERE id IN (1, 2, 3, 4, 5)")
  end

  def test_different_queries_stay_different
    refute_equal Fingerprint.call("SELECT * FROM a WHERE id = 1"), Fingerprint.call("SELECT * FROM b WHERE id = 1")
    refute_equal Fingerprint.call("SELECT * FROM a WHERE x = 1"), Fingerprint.call("SELECT * FROM a WHERE y = 1")
  end

  def test_digits_in_identifiers_are_kept
    sql = 'SELECT "t1"."col_2" FROM "orders_2024" AS t1'

    assert_equal sql, Fingerprint.call(sql)
  end

  def test_statements_the_gem_already_masked_are_unchanged
    masked = 'SELECT "products".* FROM "products" WHERE "products"."id" = ? LIMIT ?'

    assert_equal masked, Fingerprint.call(masked)
  end

  def test_nil_is_empty
    assert_equal "", Fingerprint.call(nil)
  end
end
