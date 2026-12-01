# Roadmap

Items marked **(in progress)** are already being built in open, stacked PRs.
Don't start them separately; review and merge those PRs in order instead.

## 0.1.0 — first pub.dev release

- [x] Core queue: interceptor, flush with backoff, strict order, dead letters,
      idempotency keys, memory storage (PR #1)
- [x] Status stream: `events` and `status` for Riverpod / Bloc UIs
- [x] Jitter and `Retry-After` support
- [x] Auto-flush helper: timer, "back online" trigger, wake-up when a retry
      delay ends
- [x] Persistent storage: key-value adapter (shared_preferences, Hive...) and
      file storage for mobile/desktop
- [x] Web storage (`localStorage`) and tests in Chrome in CI
- [x] Release prep: pub.dev metadata, publish dry-run, pana score, tag-based
      publishing (first publish by hand: see RELEASE.md)

## 0.2.0

- [ ] CI: lower the pana `--exit-code-threshold` to 0 (possible once `main`
      has the pubspec, i.e. after PR #1 is merged)
- [ ] Response cache for reads: cache-first / network-first, expiry time
- [ ] Flutter example app (offline demo)
- [ ] `retryDeadLetter` checks storage, not the caller's copy (review note on
      PR #1)
- [ ] `FlushResult.notDue` wording / separate count for held-back requests
      (review note on PR #1)

## 0.3.0

- [ ] Inspector widget for the queue and dead letters (separate Flutter
      package, `resilient_dio_inspector`)
