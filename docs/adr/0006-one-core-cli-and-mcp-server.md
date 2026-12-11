# 0006. One core, two surfaces: CLI and MCP server

Date: 2026-12-10
Status: Proposed

## Context

The toolkit must be usable by people at a terminal and by agents such as Claude Code.
Both need the same analyzers, adapters and guardrails.

## Decision

- All logic lives in the toolkit core (adapters, analyzers, memory, guards). The CLI and the
  MCP server are thin layers over it, so they cannot drift apart or bypass ADR 0003.
- **CLI** (`rails-observe`, built with Thor; built with `OptionParser` instead, see ADR 0014): each analyzer is a command that prints
  findings with no LLM needed (`slow`, `errors`, `deploy-diff`, `explain <issue>`), plus
  `investigate` (runs the evidence-first loop with the `anthropic` gem and an API key from
  the environment), `feedback`, and `doctor`.
- **MCP server** (stdio, `mcp` gem): exposes the analyzers and memory recall/feedback as
  tools. No model runs inside it; the client's agent does the reasoning and must follow
  the `Diagnosis` format from ADR 0004. Only the read-only tool surface from
  ADR 0003 is registered.
- Configuration is one file (`.rails-observe.yml`) naming backends, source checkout path
  and budgets; secrets come from environment variables.

## Alternatives considered

- **MCP only.** Fewer surfaces, but no way to run it in CI or a terminal without an
  agent, and harder to test analyzers by hand.
- **CLI only.** Misses the main use case: agents calling tools directly.
- **A web UI or chat bot first.** More to build; the delivery surface can come after the
  core is proven.

## Consequences

- The `investigate` command makes the toolkit an LLM client with a key, cost and
  its own prompt to evaluate; MCP mode has none of that.
- Tool descriptions in the MCP server are part of the product: they steer agent behavior
  and are reviewed like code.
- Two gems of ours depend on `mcp` and `anthropic`, both young; pin versions and wrap
  them behind small interfaces.
