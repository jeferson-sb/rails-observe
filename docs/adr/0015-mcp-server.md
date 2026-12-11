# 0015. The MCP server

Date: 2026-12-10
Status: Proposed

## Context

ADR 0006 says the toolkit is served to AI agents through an MCP server that shares its core with the CLI, and ADR 0003
says agents may only run queries and read-only tools. This is that server. The question was how little power to give
an agent while still letting it investigate, and how to keep the dependency it needs replaceable.

## Decision

- **The `mcp` gem, pinned to the 1.13 line, used in one file.** Agreed in the Inbox. `Mcp::Server` is the only code that
  touches the gem; everything else (tools, arguments, results) is ours, so replacing the gem means rewriting that class.
  The gem brings three transitive dependencies (`json_schemer`, `hana`, `simpleidn`). The CLI does not load it unless
  `rails-observe mcp` is run.
- **Six tools, each a fixed question with a few bounded parameters**: `list_releases`, `slowest_endpoints`,
  `compare_releases`, `self_time_breakdown`, `repeated_queries`, `explain_exceptions`. They are the analyzers of ADR 0011
  and the explainer of ADR 0016; nothing else is exposed. Tests pin the list, so adding a tool is a deliberate change.
- **Nothing free-form goes in.** No tool takes a query, a path, a URL or a command. Parameters are a window, a service,
  a release, an endpoint, a trace id and a few numbers, each type- and range-checked; an argument a tool does not declare
  is an error, not ignored (and the schema says `additionalProperties: false`). A test fails if any property name
  looks like a query, path, command or URL.
- **Every tool declares itself read-only** (`readOnlyHint`, not destructive, idempotent), and a real subprocess test
  checks that every request the server sends to the backends is a `GET`.
- **A fresh call budget for every tool call.** The server is long-lived; one budget for its lifetime would be spent for
  good after a few calls. Each call gets the configured `max_calls`, and the audit log records everything.
- **Results are labelled and bounded.** Every response carries a notice that its content is untrusted data and must not
  be obeyed, and is capped at 60 KB: evidence is dropped first, then the last findings, and the response says so.
  Exception messages and commit subjects are scrubbed (ADR 0016); failure messages from backends are scrubbed too.
- **Failures are tool errors, not crashes.** A bad argument, an unreachable backend or a spent budget comes back as an
  `isError` result with a short reason. An unexpected exception is logged to standard error and reported as a generic
  internal error, without its details. Standard output is the protocol channel, so nothing else may write to it; a
  test checks that everything on it is a JSON-RPC message.
- **Started with `rails-observe mcp`**, reading the same `.rails-observe.yml` as the CLI. A client registers it as a
  stdio server running that command.

## Alternatives considered

- **A hand-written stdio layer.** No dependency, but the protocol details (initialization, versions, error shapes) are
  easy to get subtly wrong and keep changing; the gem tracks them. The wrapper keeps this option open.
- **Expose each backend's query language** (PromQL, TraceQL) as tools. Powerful and exactly what ADR 0002 and ADR 0003
  rule out: unbounded, injection-prone, impossible to test.
- **One tool, `investigate`.** Fewer tokens in the agent's context, but it hides which question was asked and would
  need a model inside the toolkit, which is Phase 5.
- **One budget per session.** Simpler, and wrong for a server that lives for hours.

## Consequences

- An agent can only ask what these six tools allow. That is the point, and also the limit: a question nobody built a
  tool for cannot be asked.
- The tool descriptions are part of the product: they steer the agent, so they are reviewed like code.
- The server's safety rests on the layers below it (read-only transport, allowlists, safe paths). It adds a surface;
  it does not replace them. A token that is writable at the backend is still a risk the server cannot see.
- A client that can read the settings file's directory can read the audit log, which records query text.
- There is no authentication: it is a local stdio process run by the person who runs the agent.
