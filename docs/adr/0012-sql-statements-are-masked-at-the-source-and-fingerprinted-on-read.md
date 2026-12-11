# 0012. SQL statements are masked at the source and fingerprinted on read

Date: 2026-12-10
Status: Proposed

## Context

The in-app gem records each SQL statement as a span attribute, and the toolkit counts repeated statements to
find N+1 queries. Both assumed that Rails sends values separately from the SQL text, so a statement would read
`WHERE order_id = ?`. Reading real traces showed otherwise: statements arrive as
`WHERE "order_items"."order_id" = 590 /*action='index',controller='orders'*/`, with the value inlined and a
query-log comment appended. Two problems followed:

1. **Privacy.** Any literal in a query, such as an email or a token in a `WHERE`, was copied into every trace
   that ran it, contradicting what `CONTRACT.md` promised.
2. **Analysis.** Two runs of one query never had the same text, so a loop of 115 queries looked like 115
   different statements.

## Decision

- **Mask at the source.** The gem passes every statement through `Rails::Observe::SqlMask` before it is
  recorded: string and numeric literals become `?`, comments are removed, `IN (...)` lists collapse to
  `IN (?)`, and whitespace is normalized. The mask is always on; it is the default behavior of the SQL spans,
  not an option. Identifiers containing digits (`orders_2024`) are left alone.
- **Fingerprint on read.** The toolkit applies the same rules (`Analyzers::SqlFingerprint`) before grouping or
  reporting a statement, so traces recorded before the mask existed, or by other instrumentations, still
  group correctly and never put a value into a finding. The two gems share no code on purpose; the rules are
  specified here and tested on both sides.
- **Findings and evidence carry only the fingerprint.** The raw trace is still available through the backend.
- `CONTRACT.md` now says what `db.statement` contains.

## Alternatives considered

- **Turn on prepared statements so Rails sends `?`.** Depends on the adapter and configuration, and does not
  protect an app that builds SQL with interpolation.
- **Mask only in the toolkit.** Leaves the values in the telemetry backend, where it is the wrong place to
  discover them.
- **Drop `db.statement` altogether.** Loses what makes slow-query and N+1 diagnosis possible.
- **A real SQL parser.** More precise, but a heavy dependency and its own failure modes; a regular-expression
  mask is conservative (it can over-mask, not leak a quoted value) and easy to audit.

## Consequences

- The mask is a heuristic. It handles standard quoting, doubled quotes, numbers, comments and `IN` lists. It
  does not understand dollar-quoted strings, vendor-specific literals or values hidden in a function call's
  arguments written as identifiers; those need review per database.
- Over-masking is possible: a numeric constant that is part of the query's shape (`LIMIT 1`) also becomes `?`.
  That is acceptable for grouping and for privacy.
- Traces recorded before the change still hold values in the backend until they expire.
- This covers SQL only. Exception messages (which can embed values, for example `RecordInvalid`) and event
  payloads are covered by the configurable redaction of [ADR 0017](0017-redaction.md).
