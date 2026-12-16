# 0021. Publishing the toolkit to rubygems.org as an alpha

Date: 2026-12-14
Status: Proposed

## Context

The toolkit is the part of rails-observe people can try without touching their app: it needs only a Ruby and the URLs of their
backends. Until now it ran from a checkout, so the MCP registration held a path to this repository and `bin/rails-observe` needed
Docker. The in-app gem is not part of this decision: it goes inside someone's production app, it was under `Rails::Observe`
(renamed to `RailsObserve` in [ADR 0022](0022-in-app-gem-namespace.md)), and it has only run in the example app.

A published version cannot be taken back. `gem yank` hides it, but the name and the number are never reused.

## Decision

- **Publish `rails-observe-toolkit` `0.1.0` first, and call it an alpha in words, not in the version.** The version is a plain
  `0.1.0`, so `gem install rails-observe-toolkit` works without `--pre`. The alpha is stated in the gem summary and description, the
  first lines of the README and the changelog. While the major version is `0`, the CLI output, the MCP tool schemas and the settings
  file may change in any release, and the changelog lists each change.
- **Versions follow SemVer; the in-app gem and the toolkit are versioned separately.** Their only link is the telemetry contract
  (`SUPPORTED_CONTRACT_VERSION`, `gems/rails-observe/CONTRACT.md`), so a toolkit release says which contract it reads.
- **Tags are `rails-observe-toolkit-v<version>`**, because one repository will hold more than one gem.
- **Release by trusted publishing, with no API key stored anywhere.** Pushing a tag runs `.github/workflows/release-toolkit.yml`. It
  checks that the tag matches `VERSION`, runs the toolkit's tests, builds the gem and pushes it with a short-lived token that
  rubygems.org issues to that workflow through OIDC. For the first release the gem does not exist yet, so the trusted publisher is
  registered as a *pending* publisher on rubygems.org (see `docs/releasing.md`).
- **MFA is required on the gem** (`rubygems_mfa_required`), so a stolen password alone cannot publish.
- **The package holds `lib`, `exe`, the README, the changelog and the license, and nothing else.** A test checks the list: no tests,
  evals or scratch files, every listed file exists, the changelog has an entry for the version, and the README has no relative links
  (they break on the gem page, so they point at GitHub).
- **The author is named, with no email address.** What a gemspec lists is public on rubygems.org for good.
- **The links point at the `poc` branch**, the only branch today. GitHub redirects links to a renamed branch, so they survive a
  rename to `main`.

## Consequences

- Anyone can install the toolkit, and the MCP registration is `rails-observe mcp` instead of a path into a checkout. That also
  settles the open item about how CI gets the toolkit.
- Every `0.x` release is a promise to write a changelog entry, and a breaking change to a tool schema is visible there.
- The release workflow has never run against rubygems.org, so the first tag is its test. A failed run publishes nothing and can be
  rerun.
- The toolkit's dependencies (`mcp`, `ruby_llm`, `sqlite3`) come with it, though most commands need none of them. `sqlite3` has
  native code that is compiled on install, or fetched as a prebuilt gem. Splitting them into optional extras is possible later.

## Alternatives considered

- **A prerelease version (`0.1.0.alpha1`).** Honest, but `gem install` then needs `--pre` and Bundler needs `>= 0.1.0.alpha1`; for a
  tool that people are asked to try, that is friction without a gain over saying "alpha" in the text.
- **Publishing both gems now.** The in-app gem would claim a namespace and a name we may want to change, and it carries a heavy
  OpenTelemetry dependency list into other people's production apps. It waits.
- **A long-lived `RUBYGEMS_API_KEY` in GitHub secrets.** Simpler to set up, but a leaked key can publish anything until someone
  notices. Trusted publishing has nothing to leak.
- **`bundle exec rake release` through the `rubygems/release-gem` action.** It tags and pushes from the repository root, which does not
  fit a monorepo with a tag per gem.
