# Releasing

How a gem gets to rubygems.org, and why it works this way: [ADR 0021](adr/0021-publishing-the-toolkit-to-rubygems.md).
Only `rails-observe-toolkit` is published so far. Releases are made from a tag, by a workflow, with no API key stored anywhere.

## One-time setup (before the first release)

The gem does not exist on rubygems.org yet, so the publisher is registered as a *pending* trusted publisher.

1. Sign in at <https://rubygems.org> with an account that has MFA turned on.
2. Open **Profile → Pending trusted publishers → GitHub Actions** (<https://rubygems.org/profile/oidc/pending_trusted_publishers/new>).
3. Fill in:
   - **RubyGem name:** `rails-observe-toolkit`
   - **Repository owner:** `jeferson-sb`
   - **Repository name:** `rails-observe`
   - **Workflow filename:** `release-toolkit.yml`
   - **Environment:** leave empty
4. Save. The first successful push turns it into a normal trusted publisher of the gem.
5. Copy your account ID from the pending publisher's card ("must declare this account as the gem's owner by passing
   `owner: "…"`") into the `owner:` input of the credentials step in the workflow. The first push is refused without it.
   The pending publisher expires after about 12 hours, so register it shortly before tagging.

## Making a release

1. Update `VERSION` in `gems/rails-observe-toolkit/lib/rails_observe/toolkit/version.rb` and add a `## <version>` section to
   `gems/rails-observe-toolkit/CHANGELOG.md` (a test fails without it).
2. Run the checks: `docker compose run --rm toolkit` and `docker compose run --rm toolkit bundle exec rubocop`.
3. Commit, push, then tag and push the tag:

   ```sh
   git tag rails-observe-toolkit-v0.1.0
   git push origin rails-observe-toolkit-v0.1.0
   ```

4. Watch the run in the repository's Actions tab. It stops before publishing if the tag does not match `VERSION`, or if the tests or
   rubocop fail, and it can be run again.
5. Check <https://rubygems.org/gems/rails-observe-toolkit>, then try it in a clean container:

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
