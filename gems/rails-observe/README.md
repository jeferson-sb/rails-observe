# rails-observe (in-app gem)

> **Alpha release.** The settings under `config.rails_observe` and what the gem emits may change between `0.x` versions; the
> [changelog](https://github.com/jeferson-sb/rails-observe/blob/main/gems/rails-observe/CHANGELOG.md) lists every change.

The part of rails-observe that runs inside your Rails app. It makes the app's telemetry
carry what an investigation needs, and does nothing else: it never queries a backend and
holds no credentials for one. The toolkit (a separate gem) reads this telemetry from outside.

What it does once added to the Gemfile:

- **Tags everything with the release.** `service.version` on every span and `release` on every event,
  taken from `KAMAL_VERSION`, `GIT_SHA`, a `REVISION` file or git.
- **Configures OpenTelemetry** when `OTEL_EXPORTER_OTLP_ENDPOINT` is set: Rack/Rails/ActiveJob and
  friends via `opentelemetry-instrumentation-all`, plus a span per SQL statement (the Ruby SDK has none for SQLite).
- **Writes structured events as JSON lines** (`Rails.event`), with request id and trace id.
- **Explains exceptions.** For anything passed to `Rails.error.report` (including unhandled request
  errors) it emits `exception.reported` with classified stack frames and a stable fingerprint, and
  marks the request span with the same facts.
- **Announces boots.** `app.booted` carries the release, so deploys show up as a new release appearing.

Everything it emits is specified in [CONTRACT.md](https://github.com/jeferson-sb/rails-observe/blob/main/gems/rails-observe/CONTRACT.md).

## Setup

```ruby
# Gemfile
gem "rails-observe"                # Rails 8.1 or newer, Ruby 3.3 or newer
```

Then run `bundle install`. Nothing else is needed to start: the gem is a Railtie, so it configures itself when the app boots.
The settings below are optional.

```ruby
# config/environments/production.rb
config.rails_observe.event_destination = :stdout   # nil (default), :stdout, or a path like "log/events.jsonl"
config.rails_observe.replace_text_logs = true      # drop Rails' plain-text request and job lines
```

```sh
OTEL_EXPORTER_OTLP_ENDPOINT=http://tempo:4318  # turns tracing on
```

Events and spans are redacted before they leave the app, on by default: values under keys such as `password`, `token`
or `secret`, the app's `filter_parameters`, emails and bearer tokens. Add to it per app (ADR 0017):

```ruby
config.rails_observe.redaction.keys << "cpf"                       # more name fragments to hide
config.rails_observe.redaction.patterns << /\b\d{3}\.\d{3}\.\d{3}-\d{2}\b/
config.rails_observe.redaction.drop_attributes << "client.address" # span attributes removed outright
config.rails_observe.redaction.logstop = true                      # also use the Logstop gem: phones, SSNs, card numbers (see below)
```

Logstop (`gem "logstop"`, which you add yourself; it is not a dependency of this gem) is an optional extra pass after these rules. It adds
phone numbers, US social security numbers, card numbers and URL-encoded emails, and with `logstop = { ip: true }` (or `mac:`) IP addresses; its switches are
`email phone credit_card ssn url_password ip mac`. Whatever it hides is written `[redacted]`, like everything else. Turning it on without the gem installed
stops the app at boot with a message, rather than quietly redacting less. Its card rule is a 16-digit pattern with no checksum, so an ordinary 16-digit number
starting with 3 to 6 can be hidden too.

All options are in `lib/rails_observe/configuration.rb`. Everything has a default.

## Development

No local Ruby needed; from the monorepo root:

```sh
docker compose run --rm gems                        # tests
docker compose run --rm gems bundle exec rubocop    # lint
```

The example app in `examples/ecommerce` uses this gem and has integration tests for it.
