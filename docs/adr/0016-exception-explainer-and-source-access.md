# 0016. The exception explainer and how it reads source

Date: 2026-12-10
Status: Proposed

## Context

Understanding a stack trace needs the code it points at, who last changed it, and which version of the code ran.
Telemetry carries the file, line and function of each frame, but not the code around it. The question, answered in the
Inbox, was how the toolkit should get at the source: a local checkout, a remote fetch, or only what telemetry holds.
Because file names come from telemetry, which can be written by anyone who can send a request, reading them is a
security boundary.

## Decision

- **A local checkout**, set with `source_root` (relative to `.rails-observe.yml`) and an optional `source_path_prefix`
  (default `/rails`, where the app lives in its image). The prefix turns the container paths in traces into checkout paths.
  With no `source_root` the explainer still works and says it has no code or blame to show.
- **The code that ran, when the checkout can say.** If the release is a commit the checkout has (Kamal reports the
  git SHA, with an `_uncommitted_` suffix for a dirty deploy), code, blame and history are read at that commit, so a later
  local edit changes nothing (tested, and shown live). Otherwise the working tree is read and the report says that
  release X is not a commit in the checkout and the code may differ. A dirty deploy is flagged too.
- **Paths from telemetry are untrusted, so they are checked before anything is opened or run.** Only relative paths with
  a source extension (`.rb .erb .haml .slim .rake .ru .builder .jbuilder .js .mjs .ts`) are accepted; empty, hidden
  (`.env`, `.git`), parent (`..`), absolute, backslash and option-like (`-x`) segments are refused; a file or directory
  that resolves outside the checkout through a symlink is refused; files over 1 MB are not read.
- **Git is a narrow, read-only tool.** Only `rev-parse`, `cat-file`, `show`, `blame` and `log` can be run, as an argument
  list with no shell, with `-C` the checkout, a 10 second timeout and terminal prompts off. A revision is passed to git
  only if it is a hex SHA; anything else is never given to it. Paths are always after `--` or in `rev:./path` form.
  The `./` matters: plain `rev:path` is relative to the repository root, which reads a different file when the app lives
  in a subdirectory (as in this monorepo); a test caught that.
- **Exceptions come from the traces.** For failed requests (server spans with an error status) it reads the `exception`
  span events, parses Ruby's stack text (including the `error_highlight` decoration lines), classifies frames as app, gem
  or ruby, and finds the first app frame. Duplicates of one exception recorded on several spans of a trace count once.
- **The same fingerprint as the in-app gem**: the span's `rails_observe.exception.fingerprint` when present, else the
  documented recipe (class, top frame path, label). Findings group by it, most requests affected first.
- **Messages and commit subjects are scrubbed**: emails, bearer tokens, `password=`/`token=`-style pairs, URL credentials,
  card-like numbers and, when the text contains SQL, its quoted values. Blame carries a name, a date and a subject, never
  an email address. The report says the scrubbing is pattern matching, not a guarantee.
- **Everything missing becomes a note**: no checkout, a file not in it, no git, no commits, an untracked file.

## Alternatives considered

- **Fetching from a remote at the release SHA.** Always the right commit, but needs credentials and network in the
  toolkit, which is meant to hold read tokens for observability and nothing else.
- **Only what telemetry carries.** No setup, but no code, no blame, and no way to tell whether the code changed.
- **Letting the in-app gem attach source lines to the exception event.** Exact and cheap, but puts source code into
  telemetry for everyone with read access to it, and widens what leaves the app.

## Consequences

- The toolkit reads files and runs git on the machine it runs on, driven by data an attacker may influence. The checks
  above are the defence, and they are tested with hostile paths and a mutation check that the symlink guard matters.
  A checkout whose own git configuration is hostile is out of scope: it is the user's repository.
- Blame is as good as the history in the checkout. A shallow clone or a squashed history attributes lines to the wrong person.
- `source_path_prefix` must match the image layout; a wrong one finds no app frames and explains nothing, which the
  report shows as the top frame being a gem or Ruby frame.
- Scrubbing can miss a personal datum with an unusual shape, and cannot see one that is not text. The configurable
  redaction of [ADR 0017](0017-redaction.md) now covers every report on top of it, source lines included.
