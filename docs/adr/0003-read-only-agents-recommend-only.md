# 0003. Agents are read-only and recommend-only

Date: 2026-12-10
Status: Proposed

## Context

Agents will read logs, traces, metrics and stack traces. That data is untrusted: it can
contain secrets, personal data and text crafted to manipulate a model (prompt injection).
Agents must not be able to change the systems they observe, and cost or load from queries
must be bounded.

## Decision

Read-only is enforced in layers, because only the first is a hard guarantee:

1. **Credentials.** Each backend gets a token scoped read-only. Setup docs list the exact
   scopes per backend, and `rails-observe doctor` warns when a token can do more than
   it should where the backend lets us check.
2. **Tool surface.** Agents (via MCP or the CLI's `investigate`) only receive the query
   operations from ADR 0002 and the memory operations from ADR 0005. No shell, no
   file writes, no generic HTTP, no raw query passthrough.
3. **HTTP guard.** Adapters talk through a `ReadOnlyClient` that allowlists method and
   path patterns per adapter, because some query APIs use POST. Anything else raises.
4. **Budgets.** Maximum time range, row count, response size and request timeout per call,
   plus a maximum number of calls per investigation.
5. **Audit log.** Every backend call and tool invocation is written to a JSONL audit log
   (who, what, window, duration, result size).
6. **Untrusted output.** Tool results are truncated, size-capped and passed to the model
   labelled as data. Obvious secrets and PII are scrubbed before they leave the toolkit.

Agents **recommend** actions (rollback a deploy, open an issue, a proposed patch) as
`Recommendation` objects with rationale, evidence references and risk. Nothing is executed
by the toolkit. A human acts on a recommendation.

The one allowed write is to the toolkit's own incident memory (ADR 0005), never to a backend.

## Alternatives considered

- **Trust the model to behave.** Not a control.
- **Allow low-risk actions (acknowledge an alert, add a comment).** Useful later, but each
  one needs its own approval flow and ADR; not for a proof of concept.
- **Sandbox only (container and network policy).** Good defense in depth for later, but it
  doesn't limit what a legitimate read token can fetch or cost.

## Consequences

- Safe to hand the MCP server to a model with little supervision, at the price of agents
  that cannot close the loop themselves.
- Credentials have to be set up per backend with care, and that part is outside our code.
- Budgets can cut off an investigation early; the output says so instead of guessing.
