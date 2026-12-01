# Releasing resilient_dio

## First release (0.1.0): by hand, once

pub.dev only allows automated publishing for a package that already exists,
so the first version is published from your own machine.

1. Merge all release PRs into `main` and pull it:
   `git checkout main && git pull`.
2. Sign in to [pub.dev](https://pub.dev) with your Google account (this
   creates your pub.dev account).
3. Check the package:
   ```bash
   dart pub get
   dart test
   dart pub publish --dry-run
   ```
   The dry run must show no warnings.
4. Publish:
   ```bash
   dart pub publish
   ```
   It opens a browser to sign in the first time. Type `y` to confirm.
   **Publishing is permanent:** a version can't be deleted or changed, only
   retracted within 7 days or marked discontinued.
5. Tag the release so the history matches:
   ```bash
   git tag v0.1.0
   git push origin v0.1.0
   ```
   The publish workflow will run for this tag and fail, because automated
   publishing isn't on yet and 0.1.0 already exists. That's expected; ignore
   it.

## Turn on automated publishing (once, after 0.1.0 is live)

1. Open `https://pub.dev/packages/resilient_dio/admin`.
2. Under **Automated publishing**, click **Enable publishing from GitHub
   Actions**.
3. Repository: `Vishal2066/resilient_dio`. Tag pattern: `v{{version}}`.
4. Optional but recommended: tick **Require GitHub Actions environment**,
   name it `pub.dev`, create an environment with the same name in the GitHub
   repo settings (Settings → Environments) with yourself as required
   reviewer, and add `environment: pub.dev` under `with:` in
   `.github/workflows/publish.yml`. Then every publish waits for your
   approval in GitHub.

## Every later release

1. In a PR: bump `version` in `pubspec.yaml` and add a `## <version>` section
   at the top of `CHANGELOG.md`. Merge it.
2. Tag `main` and push the tag:
   ```bash
   git checkout main && git pull
   git tag v0.1.1
   git push origin v0.1.1
   ```
3. The **Publish to pub.dev** workflow publishes it. The tag must match the
   pubspec version exactly.

Use `0.x.y` while the API may still change: bump `y` for fixes and new
features, `x` for breaking changes.
