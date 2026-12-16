# Releasing

How a gem gets to rubygems.org, and why it works this way: [ADR 0021](adr/0021-publishing-the-toolkit-to-rubygems.md) and
[ADR 0023](adr/0023-publishing-the-in-app-gem.md). Releases are made from a tag, by a workflow, with no API key stored anywhere.

| Gem | Folder | Tag | Workflow | Status |
| --- | --- | --- | --- | --- |
| `rails-observe-toolkit` | `gems/rails-observe-toolkit` | `rails-observe-toolkit-v<version>` | `release-toolkit.yml` | published, 0.1.0 |
| `rails-observe` (in-app) | `gems/rails-observe` | `rails-observe-v<version>` | `release-rails-observe.yml` | ready, not published |

## One-time setup, per gem (before its first release)

A gem that does not exist yet is registered as a *pending* trusted publisher.

1. Sign in at <https://rubygems.org> with an account that has MFA turned on.
2. Open **Profile → Pending trusted publishers → GitHub Actions** (<https://rubygems.org/profile/oidc/pending_trusted_publishers/new>).
3. Fill in the gem name, **Repository owner** `jeferson-sb`, **Repository name** `rails-observe`, the **Workflow filename** from the table
   (the file name only, not its path) and leave **Environment** empty.
4. Save. The first successful push turns it into a normal trusted publisher of the gem.
5. The pending publisher's card shows your account ID ("must declare this account as the gem's owner by passing `owner: "…"`"). It must be
   the `owner:` input of the credentials step in that gem's workflow (already set to `258590`); the first push is refused without it.
   The pending publisher expires after about 12 hours, so register it shortly before tagging.

## Making a release

1. Update `VERSION` in the gem's `lib/.../version.rb` and add a `## <version>` section to its `CHANGELOG.md` (a test fails without it).
   A change to what the in-app gem emits also bumps `CONTRACT_VERSION` and `CONTRACT.md`.
2. Run the checks: `docker compose run --rm toolkit` or `docker compose run --rm gems`, each followed by `bundle exec rubocop`
   (for example `docker compose run --rm gems bundle exec rubocop`).
3. Commit, push, then tag and push the tag (use the gem's tag from the table):

   ```sh
   git tag rails-observe-v0.1.0
   git push origin rails-observe-v0.1.0
   ```

4. Watch the run in the repository's Actions tab. It stops before publishing if the tag does not match `VERSION`, or if the tests or
   rubocop fail, and it can be run again.
5. Check the gem's page on rubygems.org, then try it in a clean container:

   ```sh
   docker run --rm ruby:3.4 sh -c "gem install rails-observe-toolkit && rails-observe help"
   ```

## Publishing by hand

If the workflow cannot be used, build and push from a container so no local Ruby is needed. Rubygems asks for a one-time MFA code:

```sh
docker run --rm -it -v "$PWD/gems/rails-observe-toolkit":/src -w /src ruby:3.4 \
  sh -c "gem build rails-observe-toolkit.gemspec && gem signin && gem push rails-observe-toolkit-*.gem"
```

## Taking a release back

`gem yank rails-observe-toolkit -v 0.1.0` hides a version from new installs. The number cannot be reused, so fix forward with the
next version.
