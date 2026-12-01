# Roadmap

Items marked **(in progress)** are already being built in open, stacked PRs.
Don't start them separately; review and merge those PRs in order instead.

## 0.1.0 — first pub.dev release

- [x] Core queue: interceptor, flush with backoff, strict order, dead letters,
      idempotency keys, memory storage (PR #1)
- [x] Status stream: `events` and `status` for Riverpod / Bloc UIs
- [ ] Jitter and `Retry-After` support **(in progress)**
- [ ] Auto-flush helper: timer, "back online" trigger, wake-up when a retry
      delay ends **(in progress)**
- [ ] Persistent storage: key-value adapter (shared_preferences, Hive...) and
      file storage for mobile/desktop **(in progress)**
- [ ] Web storage (`localStorage`) and tests in Chrome in CI **(in progress)**
- [ ] Release prep: pub.dev metadata, publish dry-run, pana score, tag-based
      publishing **(in progress)**

## 0.2.0

- [ ] Response cache for reads: cache-first / network-first, expiry time
- [ ] Flutter example app (offline demo)
- [ ] `retryDeadLetter` checks storage, not the caller's copy (review note on
      PR #1)
- [ ] `FlushResult.notDue` wording / separate count for held-back requests
      (review note on PR #1)

## 0.3.0

- [ ] Inspector widget for the queue and dead letters (separate Flutter
      package, `resilient_dio_inspector`)
