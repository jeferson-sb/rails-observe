# Architecture decision records

Meaningful design decisions, in the order they were made, each with its context, the alternatives considered and the consequences.
Every one is **Proposed**: implemented and tested, but not yet reviewed by a person. A later record may refine an earlier one (for example
0019 and 0020 build on 0002 and 0016, and 0018 on 0004 and 0005); the records are not rewritten, they point forward.

| # | Decision |
| --- | --- |
| [0001](0001-two-gems-in-app-and-out-of-process.md) | Two gems: an in-app gem and an out-of-process toolkit |
| [0002](0002-capability-based-backend-interface.md) | Backend interface: capabilities and intent-level operations |
| [0003](0003-read-only-agents-recommend-only.md) | Agents are read-only and recommend-only |
| [0004](0004-evidence-first-investigation.md) | Evidence-first investigations |
| [0005](0005-incident-memory.md) | Incident memory instead of a log archive |
| [0006](0006-one-core-cli-and-mcp-server.md) | One core, two surfaces: CLI and MCP server |
| [0007](0007-seeded-faults-as-testbed-and-evals.md) | Seeded faults as the testbed and the eval fixtures |
| [0008](0008-in-app-gem-owns-the-telemetry-contract.md) | The in-app gem owns the telemetry contract |
| [0009](0009-read-only-transport-layer.md) | Transport layer for Tempo and Prometheus |
| [0010](0010-tempo-and-prometheus-adapters.md) | Tempo and Prometheus adapters |
| [0011](0011-analyzers-report-findings-with-evidence-and-limits.md) | Analyzers report findings with evidence and limits |
| [0012](0012-sql-statements-are-masked-at-the-source-and-fingerprinted-on-read.md) | SQL statements are masked at the source and fingerprinted on read |
| [0013](0013-seeded-fault-evals.md) | Seeded-fault evals |
| [0014](0014-cli.md) | The rails-observe CLI |
| [0015](0015-mcp-server.md) | The MCP server |
| [0016](0016-exception-explainer-and-source-access.md) | The exception explainer and how it reads source |
| [0017](0017-redaction.md) | Redaction: a few choke points, one set of rules, configurable |
| [0018](0018-investigation-loop-and-llm-providers.md) | The investigation loop, and how it talks to a model |
| [0019](0019-logs-backend-and-exception-sources.md) | A logs backend (Loki), and exceptions from more than one source |
| [0020](0020-sentry-as-the-errors-backend.md) | Sentry as the `errors` backend, built from its documentation |
| [0021](0021-publishing-the-toolkit-to-rubygems.md) | Publishing the toolkit to rubygems.org as an alpha |
| [0022](0022-in-app-gem-namespace.md) | The in-app gem lives in `RailsObserve`, not `Rails::Observe` |
| [0023](0023-publishing-the-in-app-gem.md) | Publishing the in-app gem to rubygems.org |
