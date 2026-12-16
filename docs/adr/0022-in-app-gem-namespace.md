# 0022. The in-app gem lives in `RailsObserve`, not `Rails::Observe`

Date: 2026-12-16
Status: Proposed

## Context

The in-app gem began as `Rails::Observe`, which is what RubyGems' naming convention gives a gem called `rails-observe`. Two things
argue against it. A third-party gem inside `Rails::` can collide with a constant the Rails core team adds later, and it reads as part
of Rails itself. And the toolkit already uses `RailsObserve::Toolkit` (ADR 0009), so the two halves of one product named
themselves differently, while the setting was already `config.rails_observe`.

Nothing outside the example app had used the old name, and the in-app gem is not published yet, so renaming cost almost nothing.
After a release it would break every app that uses the gem.

## Decision

- **The in-app gem's namespace is `RailsObserve`**, one top-level module shared with the toolkit's `RailsObserve::Toolkit`. Its files
  are `lib/rails_observe.rb` and `lib/rails_observe/*`, so `require "rails_observe"` loads it.
- **The gem is still called `rails-observe`.** `lib/rails-observe.rb` stays as a one-line shim so that Bundler's automatic require
  (which uses the gem name) keeps working.
- **Nothing else changes for an app:** the settings key is still `config.rails_observe`, and the telemetry contract (`CONTRACT.md`,
  version 1) is untouched. The old constant is not kept as an alias, because no release ever had it.
- **Never define anything directly under `Rails::`**: not for the gems, not in examples. `Rails::Railtie` is only referred to,
  as the base class of `RailsObserve::Railtie`.

## Consequences

- Both gems use the same naming style, and neither can collide with a constant Rails adds.
- The two gems share the `RailsObserve` module name but are never loaded together (the toolkit does not load Rails). Their
  constants do not overlap: the toolkit's live under `RailsObserve::Toolkit`.
- Bare references to constants that used to resolve through `module Rails` no longer do. The tests passed unchanged apart from the
  name, so nothing relied on that.

## Alternatives considered

- **Keep `Rails::Observe`.** It follows the naming convention, but it carries the collision and the look of an official gem, and it
  leaves the two gems inconsistent.
- **A longer, distinct name (for example `RailsObserveInApp`).** Consistent with itself, but awkward to type in an app's code and
  not needed: the two gems do not run in one process.
