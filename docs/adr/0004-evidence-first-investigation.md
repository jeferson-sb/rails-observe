# 0004. Evidence-first investigations

Date: 2026-12-10
Status: Proposed

## Context

"Root cause in seconds" is the headline goal. Language models are good at forming
hypotheses and bad at being certain; a confident but wrong root cause is worse than none,
and it costs more when people trust the tool.

## Decision

Split the work between deterministic **analyzers** and the model.

- **Analyzers** (plain Ruby, tested) query adapters and return `Finding`s: a claim
  (for example "p95 of `POST /orders` rose from 120 ms to 900 ms after deploy `a1b2c3`"),
  the numbers behind it, the exact operations and windows that produced it, and a
  link to the backend UI. First set:
  - slowest endpoints, and span self-time breakdown for a slow endpoint;
  - before/after comparison around a deploy (latency, error rate, new error groups);
  - error grouping with impact (events, users, share of traffic vs baseline);
  - stack-trace context: app vs gem frames, source at the deployed SHA, `git blame` and
    recent commits for the frames.
- The **model** (in the client's agent for MCP, or the CLI's `investigate`) may only reason
  over `Finding`s and cite them. Its output is a `Diagnosis`: ranked hypotheses, each
  with confidence, supporting and contradicting findings, and what would confirm it.
  It also lists the queries run and anything it could not check.
- Anything stated without a citation is dropped or marked as a guess.
- A seeded-fault **eval suite** (N+1 query, slow query, deploy regression, unhandled
  exception) in the `ecommerce` app measures whether the toolkit finds the real cause, runs from the
  first analyzer onward and gates changes to analyzers and prompts.

## Alternatives considered

- **Give the model raw backend access and let it explore.** Flexible, but unbounded cost,
  hard to test, and its conclusions can't be traced to evidence.
- **Pure rules, no model.** Reliable for known patterns, but can't explain novel
  failures or turn findings into a readable story.
- **Embed raw logs and let retrieval find the answer.** See ADR 0005; mostly noise.

## Consequences

- More work up front than "send everything to a model", but each analyzer is testable
  and also useful on its own from the CLI without any LLM.
- Quality is bounded by analyzer coverage; novel failure modes need a new analyzer or
  the model says it found nothing conclusive.
- Eval faults must be maintained in the example app as it grows.
