# 0005. Incident memory instead of a log archive

Date: 2026-12-10
Status: Proposed

## Context

The tool should learn from the past so repeated failures get recognised and fixes reused.
The obvious way, indexing past logs into a vector store, mostly retrieves noise: logs are
high volume, low signal, full of personal data, and say nothing about what was *decided*.

## Decision

Remember **incidents and what humans concluded about them**, in a local SQLite store.

- An `Incident` holds: a fingerprint (error class, top app frame, route), symptoms,
  evidence references (finding ids, trace and issue URLs), release SHA, the hypotheses the
  tool proposed, a status (`proposed`, `confirmed`, `rejected`), the confirmed cause and the
  resolution (text, commit or PR), timestamps.
- Humans give feedback with `rails-observe feedback <id> confirm|reject [--cause ...]`.
  Confirmed and rejected hypotheses both feed recall, so the tool stops repeating
  rejected ones.
- **Recall** runs at the start of an investigation: exact fingerprint first, then similarity
  on route, error class and time. Matches go to the model as evidence-style findings
  ("seen 3 times, last fixed by commit X"). Embedding-based similarity is a later option, not
  a starting point.
- Everything is scrubbed before storage: emails, tokens, IPs, and parameter names from
  the app's `filter_parameters`.
- This store is the only thing the toolkit writes (ADR 0003).

## Alternatives considered

- **Vector store over raw logs.** High cost, noisy retrieval, privacy exposure.
- **Backend-native history only (Sentry issue history).** Useful, but not available
  across backends and holds no hypotheses or human verdicts.
- **No memory.** Simplest, but then every investigation starts from zero.

## Consequences

- Memory is only as good as the feedback loop; unconfirmed incidents stay `proposed`
  and are weighted lower.
- Fingerprints can be wrong (two causes with the same frames), so recall results are
  shown as hints with their history, never as conclusions.
- Local SQLite means the memory is per user or per machine; sharing across a team
  needs a later decision.
