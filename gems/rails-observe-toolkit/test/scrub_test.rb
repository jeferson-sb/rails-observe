require "test_helper"

class ScrubTest < Minitest::Test
  Scrub = RailsObserve::Toolkit::Scrub

  def test_removes_email_addresses
    assert_equal "Validation failed: [email] has already been taken", Scrub.text("Validation failed: ana.silva+shop@example.co.uk has already been taken")
  end

  def test_removes_bearer_tokens_and_secret_looking_pairs
    assert_equal "request failed with Bearer [redacted]", Scrub.text("request failed with Bearer eyJhbGciOiJIUzI1NiJ9.abc-def_ghi==")
    assert_equal "login failed: password=[redacted] for the account", Scrub.text("login failed: password=hunter2 for the account")
    assert_equal "rejected api_key=[redacted] by the gateway", Scrub.text("rejected api_key=sk-live-123456 by the gateway")
    assert_equal "token: [redacted]", Scrub.text("token: abc123def456")
  end

  def test_removes_credentials_in_urls
    assert_equal "could not connect to postgres://[redacted]@db.internal:5432/shop", Scrub.text("could not connect to postgres://admin:s3cret@db.internal:5432/shop")
  end

  def test_removes_card_like_numbers
    assert_equal "charge failed for [number]", Scrub.text("charge failed for 4111 1111 1111 1111")
    assert_equal "charge failed for [number]", Scrub.text("charge failed for 4111-1111-1111-1111")
  end

  def test_masks_string_literals_only_when_the_message_contains_sql
    sql = %(SQLite3::ConstraintException: UNIQUE constraint failed: INSERT INTO "users" ("name") VALUES ('Ana O''Brien'))

    assert_includes Scrub.text(sql), %(VALUES (?))
    refute_includes Scrub.text(sql), "Brien"
    assert_equal "undefined method 'percent_off' for nil", Scrub.text("undefined method 'percent_off' for nil")
  end

  def test_ordinary_messages_are_left_alone
    [ "undefined method 'percent_off' for nil", "wrong number of arguments (given 1, expected 2)", "Couldn't find Product with 'id'=100027", "execution expired" ].each do |message|
      assert_equal message, Scrub.text(message)
    end
  end

  def test_long_messages_are_truncated
    cleaned = Scrub.text("x" * 1_000)

    assert_equal Scrub::MAX_LENGTH + 3, cleaned.length
    assert cleaned.end_with?("...")
    assert_equal "abc...", Scrub.text("abcdef", max_length: 3)
  end

  def test_is_idempotent_and_tolerates_nil_and_bad_bytes
    once = Scrub.text("mail ana@example.com password=x")

    assert_equal once, Scrub.text(once)
    assert_equal "", Scrub.text(nil)
    assert Scrub.text("bad \xFF byte".b).valid_encoding?
  end
end
