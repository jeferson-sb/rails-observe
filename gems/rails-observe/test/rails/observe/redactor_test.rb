require "test_helper"
require "timeout"

class Rails::Observe::RedactorTest < ActiveSupport::TestCase
  def redactor(**options)
    Rails::Observe::Redactor.new(**options)
  end

  # ---- text

  test "hides email addresses unless that is turned off" do
    assert_equal "Validation failed: [email] has already been taken", redactor.text("Validation failed: ana.silva+shop@example.co.uk has already been taken")
    assert_equal "ana@example.com", redactor(emails: false).text("ana@example.com")
  end

  test "hides bearer tokens and credentials inside URLs" do
    assert_equal "curl failed with Bearer [redacted]", redactor.text("curl failed with Bearer eyJhbGciOiJIUzI1NiJ9.abc-def_ghi==")
    assert_equal "could not connect to postgres://[redacted]@db.internal:5432/shop", redactor.text("could not connect to postgres://admin:s3cret@db.internal:5432/shop")
  end

  test "hides the value after a sensitive name in the common forms" do
    {
      "password=hunter2 failed" => "password=[redacted] failed",
      "login failed: password: hunter2, retry" => "login failed: password: [redacted], retry",
      %(params {"token":"abc123","page":1}) => %(params {"token":[redacted],"page":1}),
      "{ :reset_token => 'abc123' }" => "{ :reset_token => [redacted] }",
      "rejected api_key=sk-live-123 by the gateway" => "rejected api_key=[redacted] by the gateway",
      "GET /reset?token=abc123&page=2" => "GET /reset?token=[redacted]&page=2"
    }.each { |input, expected| assert_equal expected, redactor.text(input), "for #{input.inspect}" }
  end

  test "the name only has to contain a fragment, as in Rails' parameter filter" do
    assert_equal "user_password=[redacted] x_auth_token=[redacted]", redactor.text("user_password=a x_auth_token=b")
  end

  test "ordinary messages are left alone" do
    [
      "undefined method 'percent_off' for nil", "Couldn't find Product with 'id'=100027", "wrong number of arguments (given 1, expected 2)",
      "execution expired", "Validation failed: Email can't be blank", "param is missing or the value is empty or invalid: email"
    ].each { |message| assert_equal message, redactor.text(message) }
  end

  test "file names that happen to contain a sensitive word are not mistaken for values" do
    frames = [
      "/rails/app/models/user_token.rb:21:in 'UserToken#generate'",
      "\tfrom /rails/app/services/secret_santa.rb:7:in 'SecretSanta#draw'",
      "/rails/app/views/passwords/reset.html.erb:3:in 'block in render'"
    ]

    frames.each { |frame| assert_equal frame, redactor.text(frame) }
  end

  test "extra keys, regular-expression keys and extra patterns" do
    custom = redactor(keys: [ "cpf", /card_\w+/ ], patterns: [ /\b\d{3}\.\d{3}\.\d{3}-\d{2}\b/ ])

    assert_equal "cpf=[redacted]", custom.text("cpf=12345678900")
    assert_equal "card_number=[redacted]", custom.text("card_number=4111111111111111")
    assert_equal "document [redacted] rejected", custom.text("document 123.456.789-00 rejected")
  end

  test "the app's own filter fragments are honoured" do
    assert_equal "email=[redacted]", redactor(keys: [ :email ]).text("email=ana@example.com")
    assert_equal "email=[email]", redactor.text("email=ana@example.com") # without it, only the address itself is hidden
  end

  test "is idempotent" do
    once = redactor.text("mail ana@example.com password=x Bearer abc")

    assert_equal once, redactor.text(once)
  end

  test "a very long token is processed quickly" do
    Timeout.timeout(5) { assert_equal "a" * 200_000, redactor.text("a" * 200_000) }
    Timeout.timeout(5) { assert_equal "tokenx" * 20_000, redactor.text("tokenx" * 20_000) } # sensitive name, no separator
  end

  test "a pattern that cannot finish in time hides the whole text instead of leaving it unchecked" do
    slow = redactor(patterns: [ /^(a+)+\1$/ ])

    assert_equal "[redacted]", slow.text("#{'a' * 40}b")
  end

  # ---- structures

  test "a sensitive key hides its whole value, nested or not, and nil stays nil" do
    input = { user: { email: "ana@example.com", name: "Ana", password: nil, card: { number: 4111 } }, list: [ "token=abc", "ok" ], count: 3 }

    result = redactor(keys: [ "email", "card" ]).value(input)

    assert_equal({ user: { email: "[redacted]", name: "Ana", password: nil, card: "[redacted]" }, list: [ "token=[redacted]", "ok" ], count: 3 }, result)
  end

  test "keys may be strings or symbols and numbers and booleans pass through" do
    assert_equal({ "a" => 1, :b => true, "secret" => "[redacted]" }, redactor.value({ "a" => 1, :b => true, "secret" => "x" }))
  end

  # ---- span attributes

  test "span attributes are cleaned, sensitive names hidden and dropped ones removed" do
    attributes = {
      "http.request.method" => "POST", "http.response.status_code" => 500, "url.path" => "/users/ana@example.com",
      "user.email" => "ana@example.com", "http.request.header.authorization" => "Bearer abc", "client.address" => "203.0.113.9",
      "exception.message" => "Validation failed: ana@example.com", "tags" => [ "a@b.co", "ok" ]
    }

    result = redactor(keys: [ "email" ], drop_attributes: [ "client.address" ]).attributes(attributes)

    assert_equal "POST", result["http.request.method"]
    assert_equal 500, result["http.response.status_code"]
    assert_equal "/users/[email]", result["url.path"]
    assert_equal "[redacted]", result["user.email"]
    assert_equal "[redacted]", result["http.request.header.authorization"]
    assert_equal "Validation failed: [email]", result["exception.message"]
    assert_equal [ "[email]", "ok" ], result["tags"]
    refute result.key?("client.address")
  end

  test "attributes tolerates nil and does not change its input" do
    original = { "url.path" => "/x?token=abc" }

    assert_nil redactor.attributes(nil)
    assert_equal "/x?token=[redacted]", redactor.attributes(original)["url.path"]
    assert_equal "/x?token=abc", original["url.path"]
  end

  test "the contract's own fields are not mistaken for sensitive ones" do
    event = {
      exception_class: "NoMethodError", fingerprint: "5de66c9f544165f0", handled: false, severity: :error, source: "application.action_dispatch",
      top_frame: { kind: :app, path: "app/services/place_order.rb", line: 43, label: "PlaceOrder#discount_percent" },
      frames: [ { kind: :gem, path: "lib/rack.rb", line: 9, label: "call", package: "rack-3.1.8" } ],
      request_id: "d838ac30-bed", http_method: "POST", path: "/orders", release: "a1b2c3", environment: "production", hostname: "web-1", pid: 12
    }

    assert_equal event, redactor.value(event)
  end
end
