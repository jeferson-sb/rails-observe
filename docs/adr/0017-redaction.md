# 0017. Redaction: a few choke points, one set of rules, configurable

Date: 2026-12-10
Status: Proposed

## Context

Telemetry carries personal and secret data in places nobody chose to put it: a `RecordInvalid` message that quotes an
email, a request parameter in an event payload, a token in a URL, a key assigned in the source lines `explain` shows.
ADR 0012 masked SQL literals at the source; ADR 0016 scrubbed exception messages on read with a fixed pattern list.
Neither was configurable, and neither covered event payloads or span attributes. The request (from the user, early on)
was an option to redact sensitive information that honours `filter_parameters`, lives in one place that every
outgoing path goes through, and is configurable per app. The Inbox answer confirmed that shape.

Two different things can leave the system, so there are two boundaries:

1. **The app emits telemetry** (JSON events, spans, span events such as recorded exceptions) to places it does not control.
2. **The toolkit returns reports** to a human or an AI agent, built from telemetry written by anyone who could send a request, and from source code.

## Decision

- **In the app, two choke points, one `Redactor`.**
  - JSON events: `JsonSubscriber` passes `payload`, `tags` and `context` through the redactor before serializing.
  - Spans: a `RedactingExporter` wraps the OTLP exporter and redacts every span's attributes and events (so recorded
    exceptions, whatever instrumentation wrote them) just before export. The SDK skips its default exporter once a
    span processor is added, which is what lets the gem install this decorator without patching any instrumentation.
    Redaction at export, not at each call site, is what makes "one place" true.
- **In the toolkit, one `Redaction::Policy` at the two outputs.** Every report goes through `Policy#report` in
  `emit_report` (CLI) and `report_envelope` (MCP); `deploys`, `list_releases`, `doctor` details and MCP failure
  messages go through `Policy#value` or `#text`. It covers claims, data (including source lines), evidence filters,
  queries and URLs, and limits. It is defence in depth for data written before the app redacted, by an app that does
  not run the gem, or in code that was never telemetry (a key assigned in a source file).
- **The same rules, written twice.** The gem and the toolkit do not share code (ADR 0001), so each has its own
  implementation of the same behaviour. They are tested against the same cases rather than coupled.
- **What is redacted.**
  - By name: the value of any key containing `passw`, `secret`, `token`, `_key`, `authorization`, `credential`
    (the toolkit adds `email`, `crypt`, `salt`, `certificate`, `otp`, `ssn`, `cvv`, `cvc`), whole values, in structures and in
    `key=value`, `key: value`, `"key":"value"` and query-string text.
  - By shape in any text: emails (`[email]`), bearer tokens, credentials in URLs.
  - By configuration: extra keys, extra regular expressions, an `emails` switch, span attributes to drop entirely.
  - The app also honours `Rails.application.config.filter_parameters` (strings, symbols, regexps; procs cannot be
    evaluated here and are skipped).
- **Redaction is on by default and fails closed.** Every regular expression runs with a one second `Regexp` timeout; on
  timeout the whole text becomes `[redacted]` rather than passing through. The key pattern is anchored at a token start
  so long inputs do not backtrack. Redacting twice gives the same result. Names that only look sensitive because they
  are source files (`user_token.rb:21`) are left alone, since stack frames are what the explainer is for.
- **Settings.** In the app: `config.rails_observe.redaction` (`keys`, `patterns`, `emails`, `drop_attributes`,
  `use_filter_parameters`). In the toolkit, `.rails-observe.yml`: `redaction:` with `keys`, `patterns`, `emails`. An invalid
  pattern, a wrong type, an unknown key or a pattern over 500 characters is a usage error naming the problem; there is no
  silent fallback to weaker redaction.

## Alternatives considered

- **Redact only in the toolkit.** Simplest, but the secret is already stored in Tempo, in logs and in anything else
  reading them. Redacting at the source is the only version that protects the backends too.
- **Redact only in the app.** Misses old data, other emitters and the source code the explainer reads.
- **A span processor instead of an exporter decorator.** A processor would have to mutate spans that other processors
  and exporters also see. The decorator sits at the last point before data leaves, works on copies, and leaves the live
  spans untouched.
- **Patching each instrumentation or call site.** Many places, easy to miss one, breaks on upgrades.
- **A shared gem for the rules.** One implementation, but couples the in-app gem to the toolkit's release cycle for a small amount of code.
- **A block (`->(text) { ... }`) as the extension point.** More flexible, but not expressible in YAML for the toolkit and
  able to hang or leak; keys and patterns cover the realistic cases.

## Addendum (2026-12-11): Logstop as an optional extra pass

[Logstop](https://github.com/ankane/logstop) cannot replace this design: it works on strings, not on key names, `filter_parameters`, nested data, span attributes or `key=value`
forms, writes a fixed `[FILTERED]`, has no timeouts, and its `guard` wraps a `Logger`, which our events and spans do not go through. It overlaps only on emails and
URL passwords (about four lines per implementation). It does add what we lacked: phone numbers, US SSNs, card numbers, URL-encoded emails, and IP and MAC addresses on request.

So it is offered **alongside**, not instead: `redaction.logstop` (in the app, and in the toolkit's settings) is `false` by default, `true` for its defaults, or a hash of its
own switches (`email phone credit_card ssn url_password ip mac`; a custom `scrubber` is not accepted). It runs after our rules, its `[FILTERED]` is rewritten to `[redacted]`
so there is one mask, and the result is still idempotent and still hides the whole text if a pattern times out. It is **not a dependency of either gem**: it is loaded when the
setting is on, and a missing gem stops startup (the app at boot, the toolkit with a usage error) instead of redacting less. Checked against Logstop 1.0.0.
Its quirks stay its own: the card rule is a 16-digit pattern with no checksum, and a phone number in parentheses keeps its opening parenthesis.

## Consequences

- **This is pattern matching, not a guarantee.** A secret with no sensitive key name, no email shape and no configured
  pattern passes through (a bare card number in free text, a name, an address). Values that are not strings and sit under
  a harmless key (a numeric id) are not touched. The reports say so in their limits.
- **Over-redaction happens.** A harmless value after a key containing `token` is hidden; `email` in the toolkit hides
  more than the app does, because the toolkit's output goes to a model.
- **Other exporters are not covered.** The decorator is installed only when traces go out over OTLP (the default). With
  `OTEL_TRACES_EXPORTER` set to something else the gem warns at boot that spans are not redacted.
- **Telemetry already stored is not rewritten.** Only new spans and events are redacted at the source; the toolkit still
  redacts what it reads.
- **Cost.** Each exported span is copied and scanned. At PoC volumes this is negligible; at production volume it should
  be measured and sampling or a cheaper pre-check considered.
- **Metrics are out of scope.** Prometheus labels come from span-metric dimensions the gem chooses (service, endpoint,
  release), none of them user data. The toolkit still passes them through the policy on the way out.
- The redaction contract is covered by the app's end-to-end test through the real SDK and was verified live: a span with
  an email, a token, a password in text and a recorded exception was read back from Tempo with every value masked.
