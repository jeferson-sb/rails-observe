# 0009. Transport layer for Tempo and Prometheus

Date: 2026-12-10
Status: Proposed

## Context

ADR 0003 requires read-only access to backends, enforced in layers: an HTTP guard, budgets and an
audit log. Every backend the toolkit talks to (Tempo and Prometheus now; Sentry and Datadog later)
needs the same guarantees, and nothing above the transport should be able to weaken them. The
toolkit also runs outside the Rails app (ADR 0001), so it cannot assume Rails or ActiveSupport.

## Decision

- **Standard library only.** `Net::HTTP` and `JSON`, no runtime dependencies. The namespace is
  `RailsObserve::Toolkit`, not something under `Rails::`: defining a bare `Rails` module in a process
  that is not a Rails app makes other gems believe it is one. (The in-app gem uses `RailsObserve` too, for a different reason: ADR 0022.)
- **One client, `Transport::ReadOnlyClient`, with a single public verb: `get`.** There is no method
  to send anything else, so a mistake elsewhere cannot write. It also checks an **allowlist of
  endpoints per backend** (verb plus path pattern), after refusing paths with anything but letters,
  digits and `. _ - /`, with `..` or `//`.
- **Every request is bounded** by `Transport::Limits`: connect and read timeouts, a response size
  limit enforced while streaming (a runaway response is abandoned, not buffered), redirects treated
  as errors and never followed, and credentials only through headers (a URL with credentials is
  refused). `Net::HTTP`'s own hidden retry is switched off so retries are ours to decide.
- **Retries are explicit and small:** one retry, after a connection failure or an HTTP 502, 503 or
  504. Timeouts are not retried (they already cost the full wait), nor are 4xx or 500.
- **Budget and audit.** A shared `CallBudget` counts logical calls across backends (a retry is not a
  second call; a call refused by the allowlist is not spent). An `AuditLog` writes one JSON line per
  call: backend, path, parameters, status, bytes, attempts, duration, error. Headers are never
  written.
- **Validate before sending.** The backend clients require a `TimeWindow` and refuse windows longer
  than `max_window`, limits above `max_results`, range queries above `max_points`, and queries over
  `max_query_length`. Nothing reaches the backend.
- **Typed errors**, all under `RailsObserve::Toolkit::Error`: `InvalidQuery` (refused locally),
  `QueryRejected` (the backend refused the query, with its own message), and transport errors
  (`ForbiddenRequest`, `BudgetExceeded`, `RequestTimeout`, `ConnectionFailed`, `ResponseTooLarge`,
  `InvalidResponse`, `HttpError`, `NotFound`).
- **The backend clients return the backends' raw parsed payloads.** Turning them into the capability
  interface and value objects of ADR 0002 is the next layer, so transport and normalization can
  change independently.
- **Tests use a real HTTP server on localhost**, not a mocking library, so timeouts, streaming limits
  and refused connections go through the real `Net::HTTP`. Integration tests run against the example
  app's Tempo and Prometheus and skip themselves when those are not configured.

## What the live backends taught us

- Tempo returns trace ids with leading zeros dropped: about 1 in 10 are 30 or 31 characters. The
  first version required exactly 32 hex characters and would have refused those traces. Ids of 1 to
  32 hex characters are accepted.
- Tempo's `/ready` can answer 503 for a long time after a restart (observed for about 12 minutes in the
  example stack) while it already ingests and answers searches, then stay at 200. `ready?` reports
  what Tempo says; a health check should poll rather than trust one answer.

## Alternatives considered

- **Faraday.** Middleware for retries and instrumentation, but a dependency tree for what `Net::HTTP`
  covers, and the guarantees above would have to be re-checked against its defaults. Worth revisiting
  if we need connection pooling or HTTP/2.
- **Existing client gems or vendor SDKs.** They expose every endpoint, including write and admin ones,
  with no allowlist, size limit or budget.
- **Mocking the HTTP layer in tests (WebMock).** Simpler setup, but it stubs exactly the layer whose
  timeout, streaming and retry behavior needs testing. One of the bugs found here (a silent
  `Net::HTTP` retry doubling the load on a slow backend) only shows against a real socket.

## Consequences

- No connection reuse: each call opens a connection. Fine at investigation volumes; revisit if not.
- Only GET is supported. Long PromQL expressions are capped at 4,000 characters because they travel in
  the URL; supporting POST for queries means adding allowlist rules deliberately.
- Tempo returns a whole trace in one response, so a very large trace can exceed the 5 MB limit and
  raise `ResponseTooLarge`. The limit is configurable per client.
- The audit log records query text verbatim, which is what an audit needs, but queries can contain
  application data. Treat the log like the telemetry itself.
- A read-only credential at each backend is still required (ADR 0003, layer 1); the transport cannot
  check what a token is allowed to do.
