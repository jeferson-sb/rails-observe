# 0018. The investigation loop, and how it talks to a model

Date: 2026-12-10
Status: Proposed

## Context

ADR 0004 says a model may only reason over findings and cite them, and ADR 0005 adds a memory of past incidents. Both
were written assuming one provider (the plan said the `anthropic` gem). The Inbox answers changed that: the loop must
work with any model provider, Gemini is the first one tried, a gem that speaks many providers is acceptable, and
incident memory stays in SQLite. Findings sent to a model leave the machine, so the first live runs are limited to the
example app, which holds fake data.

## Decision

- **`ruby_llm` (pinned to `~> 2.2.3`) for provider access, wrapped.** Only `investigation/llm/ruby_llm_client.rb`
  requires it, the same containment as the `mcp` gem (ADR 0015). The rest of the toolkit sees a two-method interface,
  `explore(...)` and `conclude(...)`, so the gem can be replaced and tests can use a scripted fake. It is loaded lazily:
  every other command works without it, and a missing gem is a one-line usage error that says how to install it.
  Only chat and tools are used; its agents, MCP client and code execution are not.
- **Two model calls, not one.**
  1. *Explore*: the model gets the question, the recalled incidents and the six read-only catalog tools, and calls them
     (capped rounds and calls) to gather findings.
  2. *Conclude*: a second call with **no tools** and a JSON schema, given only the numbered evidence ledger built from
     what the tools returned, and must answer with a `Diagnosis`. This avoids relying on a provider combining function
     calling with structured output, and means the model concludes from exactly the evidence it can cite.
- **The tools are the existing catalog.** The loop adds no new capability: the same fixed, bounded, read-only tools the MCP
  server serves, run through the same redaction (ADR 0017), with the same per-call budgets. The model cannot name a query,
  path or command. It recommends; nothing it says is ever executed (ADR 0003).
- **An evidence ledger gives every finding a citation id** (`F1`, `F2`, ...), and recalled incidents get `M1`, ... The model
  cites ids; it is never trusted to quote numbers.
- **Citation checks are code, not a prompt** (ADR 0004). After the model answers, each hypothesis is kept only if the ids it cites
  exist in the ledger; one that cites nothing, or only ids that do not exist, is marked a `guess` and its confidence is
  capped; unknown ids are removed and reported. The `Diagnosis` always lists the queries run (from the ledger's evidence)
  and what could not be checked (the tools' `limits`, plus anything the checks removed).
- **Nothing leaves the machine unless allowed.** `llm.allowed_services` lists the services whose findings may be sent to the
  model; `investigate` refuses any other service, and `llm` must be configured at all. The key comes from an environment
  variable named in the settings, never from the file. The example app is the only service listed.
- **Incident memory (ADR 0005, unchanged in substance)** is SQLite through the `sqlite3` gem, loaded lazily and used only by
  `investigate`, `feedback` and `incidents`. Everything stored passes through the redaction policy first. It is the one
  thing the toolkit writes. Recall is by signature (the exception fingerprint, and the endpoint), most recent confirmed
  incident first, and is shown to the model as hints with their history, never as conclusions.
- **A budget per investigation**: `llm.max_tool_calls`, `llm.max_rounds` and `llm.max_total_tokens`; the run stops and says so
  when one is hit, and the `Diagnosis` records the tokens used.

## Alternatives considered

- **Our own small HTTP client per provider (the first recommendation).** No new dependency and every request readable, but
  each provider needs its own request and response handling and ours would be tested only against our reading of
  each API. Overruled in the Inbox in favour of a gem; the interface above keeps that option open.
- **The `anthropic` gem, as the plan said.** Ties the loop to one provider, against the requirement.
- **One call with tools and a schema.** Fewer round trips, but not every provider supports both together, and the
  model could cite things it never saw.
- **Letting the gem run an autonomous agent.** Less code, but more power than needed: loops we do not control, and a path to
  tools we did not choose.
- **JSON Lines for memory.** No dependency, but the answer was SQLite, and recall queries are simpler in SQL.

## Consequences

- Two new runtime dependencies, `ruby_llm` (with a Faraday stack, `zeitwerk`, `marcel`, `base64`, `schematist`) and `sqlite3`.
  `ruby_llm` is a fast-moving 2.x library with a large surface, so it is pinned and its use is one file.
- Findings go to a third party when `investigate` runs. Redaction reduces but does not remove the risk (ADR 0017), and
  `allowed_services` makes the choice explicit per service.
- The `Diagnosis` is only as good as the analyzers and the model. The checks guarantee that a cited id exists, not that
  the model read it correctly; the eval suite measures the latter on the seeded faults.
- The redaction policy hides the value of any key containing `token`, which includes LLM token counts. The usage is therefore
  emitted as `input`, `output`, `total` and `unit`, not `*_tokens`; a test keeps it from regressing. JSON output is redacted as a
  structure, never by running the text patterns over serialized JSON, which can cut through its quoting (found by a test).
- The first real run showed the model repeating identical tool calls and spending most of its call budget on them. An identical
  repeat (same tool, same arguments, after a successful first call) is now answered from the ledger, naming the finding ids, with no
  query and no budget spent. A failed call is not remembered, since a failure may be temporary.
- `max_total_tokens` is checked between the explore and conclude calls, not inside them; the rounds and calls caps bound the
  exploring, and the output cap bounds each reply.
- Diagnosis quality is measured by `bin/eval-investigate` on a recorded eval run: the leading hypothesis must cite the finding that
  shows the seeded fault, a healthy release must not be blamed, a confirmed incident must be recalled on a repeat. It judges the
  evidence cited, not the wording, and a provider failure is inconclusive, never a pass. One sample per scenario is noisy; repeat it.
- A live Gemini run needs the user's key and costs tokens; the automated tests use a scripted fake and a fake Gemini
  server on localhost (which exercises the real `ruby_llm` code path) and spend nothing.
