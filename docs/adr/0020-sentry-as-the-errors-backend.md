# 0020. Sentry as the `errors` backend, built from its documentation

Date: 2026-12-11
Status: Proposed

## Context

ADR 0002 says the interface must be proven on a second family before it is trusted, and Sentry is that family: it has issues and stack
traces, not spans and metrics. The Inbox decision was to build the adapter against Sentry's **documented** API and a fake server, with
no real account for now, so that the example app gains no new gem and nobody has to set up a project. **This adapter has never talked to
a real Sentry.** What it rests on is the documentation read on 2026-12-11 and tests written from those response shapes.

## Decision

- **Only the organization-scoped endpoints.** The project-scoped issue list is marked deprecated in Sentry's docs, so it is not used.
  The client's allowlist is three GETs: `/api/0/organizations/<org>/issues/`, `.../issues/<id>/`, and
  `.../issues/<id>/events/<latest|oldest|recommended|id>/`. Nothing that resolves, assigns, comments or deletes is reachable, and a test
  asserts the writing verbs and the other paths are refused.
- **The token is never in the settings file.** `backends.sentry.token_env` names the environment variable that holds a token with the
  `event:read` scope; the header is built when Sentry is first used, so every command that does not use Sentry works without it. A
  rejected token is reported with a hint about the scope and never echoes the token.
- **Intent-level operations**, as in ADR 0002: `list_issues` (unresolved issues with events in the window, most frequent first, narrowed by
  release and environment), `get_issue`, `get_event` (the latest event by default). Values that go into Sentry's search syntax may contain
  only plain characters, so nothing a caller passes can add a search term.
- **Frames are normalized newest first.** Sentry lists them oldest first, with the one that raised last (stated in its event-payload docs); the
  adapter reverses them so every source gives the analyzer the same order. For a chained exception the last one is used: it is the one raised.
  `inApp` decides which frames are the app's own.
- **The analyzer takes issues as a third source** (`for_issues`, `explain --from sentry`, `source: "sentry"` in the tool). Sentry has
  already grouped, so each issue is one finding, and the finding carries Sentry's own counts (events, users, last seen) under `tracker`
  and in the claim, which say more than the few events read here.
- **One test holds the whole phase together:** the same exception given as a span event, a log event and a Sentry issue yields the same
  exception class, message, top frame and call path from the same analyzer.

## What is verified, and what is not

Verified from Sentry's documentation: the three endpoints and their parameters, the scopes, the issue and event field names, the
`entries[type=exception].data.values[].stacktrace.frames[]` shape, that frames run oldest to newest, and that `filename` is relative to
the project root.

**Assumptions not checked against a real Sentry**, to be tested when there is a project and a token:

- That `start`/`end` on the issue list return issues with events in that window (the docs describe the parameters, not this behavior).
- What the Ruby SDK puts in `function` and `module`. The gem labels frames `Klass#method`; if Sentry says only `method`, a finding's call
  path reads differently from the other sources, and the fingerprint computed here will not equal the gem's, so memory recall by
  fingerprint will not match across sources.
- Pagination: only the first page (at most 100 issues, and at most 20 are read) is used; whether a `Link` header is sent was not
  documented, and it is not needed.
- Rate limits and quotas beyond the client's existing single retry.

## Alternatives considered

- **The project-scoped endpoints:** deprecated by Sentry.
- **Sentry's own MCP server:** deferred, as in ADR 0002: its tool surface, including any write tools, would need review first.
- **Receiving Sentry webhooks:** push, not read; it would make the toolkit a server and give it something to store.
- **Adding `sentry-ruby` to the example app now** to check against a real project: a new dependency and an account, which were not agreed.

## Consequences

- The interface needed two small additions across the whole phase: an occurrence refers to a request or event instead of a trace, and it
  may carry an error tracker's counts. Nothing else in ADR 0002 had to change for a second family.
- One `explain` over Sentry costs one request for the list and one per issue read (at most 20), against the same call budget.
- Until a real check, "Sentry works" means "agrees with Sentry's documentation", and the docs, the plan and the reports say so.
