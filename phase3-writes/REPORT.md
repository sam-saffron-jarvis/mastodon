# Mastodon qsql write spike

**Scope:** opt-in request-time writes and write-adjacent reads; no workers were executed. Mastodon fork `qsql-writes` on `qsql` (`aa91294bed00ba3c9f7db4fa13209b40b4a864ed`); app measured at `04d027824` and published as `ba85b6b17` with one commit per operation and the exact same Git tree (`bb80300923758c5e59a23ca18c424ec85b1cf494`); qsql `531fbdaf1d3264b00693b69d70422cc7621c8af5`. Leave the experiment off by default. Both `QSQL_WRITE_EXPERIMENT=1` and `X-Qsql-Write: 1` are required. The previous favourite and favourite-worker flags were off, so neither can claim the other experiment's results. Rails owns authentication, controller policy, and response serialization in both lanes.

## What actually used qsql

| Classification | Replay cases | Boundary |
|---|---|---|
| Native SQL, 16 committed mutations + 1 zero-row DELETE | Unbookmark; mute/unmute conversation; create/update/delete empty list; add/remove one list member; follow/unfollow an existing hashtag; endorse/unendorse; account note; canonical domain block/unblock; notification clear; clear an empty inbox | Empty clear executes a zero-row `DELETE`; don't count it as a committed mutation. Unbookmark retains stock if callback-bearing (own bookmark or Chewy). List membership is a single active follow, not pending, self, or bulk. List delete with members stays stock. |
| Hybrid: qsql reads + Rails lifecycle | Notification dismiss; single existing marker; notification policy | Dismiss still uses `destroy!` for reconciliation; marker uses `update!` for optimistic locking and validation; policy pipelines two reads and still lets stock assign/save. The two-timeline marker mutation stays stock. |
| Native lookup/no-op controls | Already favourited; already bookmarked; duplicate canonical domain block; unchanged existing marker | Duplicate domain block still enqueues the same job. The notification policy enum failure reaches the qsql read path and returns the same **stock 500**, not an improvement or a native mutation. |
| Stock (or stock rejection before dispatch) | Status create/edit/delete, reblog/unreblog, fresh favourite/bookmark, unfavourite, pin/unpin, poll vote, follow/unfollow and unsupported list/tag/graph/notification shapes | Preserves transaction order, cross-table counters, activity/notification/conversation edges, cleanup cursors, locks, cache invalidation and job intents. Unfavourite performs its deferred delete in a worker. A diagnostic event, or a qsql preflight that falls back before writes, is not a native write. |

The replay is broader than the [25-operation primary panel](CANDIDATES.md). It is not every listed Mastodon write. Account block/mute, follow-request authorize/reject, filters, featured tags, credentials and reports were not ported or measured. No traffic frequency or production write mix was available.

## Correctness gate

| C2 replay | Exact cases | qsql-dispatched cases |
|---|---:|---:|
| Stock/stock | 70/70 | 0 |
| Stock/qsql | 70/70 | 24 |
| Stock/stock, supplemental fixtures | 72/72 | 0 |
| Stock/qsql, supplemental fixtures | 72/72 | 25 |

The supplemental fixture enables ActivityPub on the remote actor and adds a changing single-marker request plus its negative control. Remote follow/unfollow returned `200`, added/removed a `follow_requests` row, and matched `ActivityPub::DeliveryWorker` intents. The measured primary fixtures covered the OStatus-rejected remote attempt, not delivery. The changing single-marker request matched the `markers` update and optimistic version through the hybrid path. Its invalid variant returned stock-equivalent `422`. Supplemental cases were not timed.

The 24 dispatches in the original timed panel split into **16 committed qsql mutation cases, one qsql zero-row delete, two hybrid mutations, one hybrid unchanged marker, three other lookup/no-op cases, and one stock enum 500 after hybrid reads**. This split uses the committed row receipts in conjunction with the pinned SQL services/controllers; the dispatch event and row images alone do not establish DML provenance. In the parity journals a canonical missing notification terminates after a scoped native lookup with no positive `native` dispatch; this avoids a second lookup racing with an insert. An unsuccessful probe can also execute a qsql read before falling back (e.g. fresh favourite).

Each lane started from the same candidate seed and an independent owned C2 PostgreSQL clone/private Valkey socket. Comparison covered HTTP status/body bytes and exact stable headers, every committed public-table row DML operation with before/after fingerprints (including FK cascades), public sequence deltas, and ordered Redis/cache writes/publishes and Sidekiq/ActiveJob intents with job class and serialized args. Run-specific transport request ID/runtime were validated for format and presence; known nondeterministic inputs were made identical, not redacted after the fact. The initial stock A/A was 59/70: stock embeds `CURRENT_TIMESTAMP` in an account counter upsert and random follow URIs. Parity now fixes those two input sources, Rails time, and only the PostgreSQL snowflake clock; quiet timings use real inputs and no audit triggers. See `harness/EFFECTS.md` for the journal contract and `evidence/{aa,ab}.jsonl` for receipts.

Three independent family reviews used `chatgpt:gpt-6.2-sol-high` because the Claude quota was 96% (user's ≥95% cutoff). These were source reviews; runtime parity was run separately on the integrated pin, then a fourth independent review cross-checked the reported results against the receipts. They identified the dismiss retry race, now fixed, and a pre-existing legacy favourite response-count edge, excluded by keeping the legacy flags off. The checks do **not** establish worker, Redis uniqueness-middleware, delivery, transaction-failure injection, or arbitrary race parity. No work was drained or delivered; each run verifies that no owned database remains. Candidate cases include explicit negative HTTP responses, not just successes. The standalone profiler suite passed 7 tests/51 assertions, and the offline effect-journal lifecycle test, all modified Ruby syntax checks and `git diff --check` passed. The full Mastodon Rails/RSpec suite was not run.

## Timing interpretation

Full instrumented Rack requests use the same stock auth and Rack::Attack in both lanes, disposable C2 PostgreSQL and private Valkey, with worker transport stubbed. Three warm-up bundles precede 15 fresh-fixture observations per arm/run/case. Two quiet runs per database RTT reverse arm order. Extra RTT is measured against a direct `SELECT 1` on the same Unix-socket database through a private Unix relay. It is a database-latency sensitivity experiment, not a production capacity or network benchmark.

Trip counts are libpq operation/Sync proxies, grouped by selected auth hooks and non-auth. Non-auth includes data/preflight/rendering/schema, not only DML. SQL notifications count uncached statements (qsql and AR) separately from driver trips. Auth, SQL, validation, callbacks, Redis and enqueue timings are **inclusive and overlap**; total minus controller is an outside-controller proxy, not a parser-only timer. Allocation counts are process-wide deltas on serial requests. The remaining time is not all ActiveRecord; it includes request setup, application logic, serializers, GC and instrumentation. Enqueue observations represent intent handling only, and omit Sidekiq middleware and queue-network time. Explicit PostgreSQL row-lock hold and Redis lock observations are client acknowledgment proxies, not server-side waits, DML locks or end-to-end hold times.

## qsql gaps

See [QSQL-GAPS.md](QSQL-GAPS.md) for concrete call sites, workarounds, costs and issue links. The spike does not establish that qsql lacks `RETURNING`, array/JSON binds, `ON CONFLICT`, batching, locks or standalone transactions. The pressure is at the Rails boundary: participate in the owning transaction's callback lifecycle and convert a typed query row back into a correctly hydrated AR model. Neither capability replaces application-specific validators, callback ordering or federation policies.

## Results: request latency

Pooled p50/p90 in ms, **stock → opt-in**, 30 samples per arm and RTT. Per-run percentiles and all 70 cases (including errors/no-ops) are in `evidence/summary.json`. Added RTT was **0.2115–0.2121 ms** and **0.9814–1.0151 ms** at the two delay settings (four calibrations each). These are two-run repeats, not confidence intervals.

| Request | What qsql changes | Unix socket | +0.2 ms | +1 ms | DB flights stock → opt-in (auth + other) |
|---|---|---:|---:|---:|---:|
| List create | insert | 2.18/3.13 → 1.98/2.39 | 4.73/6.89 → 4.03/4.41 | 12.06/13.23 → 9.78/10.14 | 5+4 → 5+2 |
| List remove member | lock, delete | 2.16/2.49 → 1.72/1.99 | 5.44/6.41 → 4.40/4.57 | 15.15/16.08 → 12.47/12.90 | 5+7 → 5+5 |
| Empty list delete | lock, delete | 1.77/2.23 → 1.53/1.97 | 4.57/5.60 → 4.51/4.65 | 12.61/13.42 → **13.44**/14.19 | 5+5 → 5+6 |
| Follow existing hashtag | insert, stock limiter | 3.09/4.30 → 2.81/3.55 | 6.66/8.43 → 6.30/6.70 | 16.68/17.96 → 16.23/17.01 | 5+7 → 5+7 |
| Unfollow hashtag | delete | 2.44/3.39 → 2.16/3.51 | 5.74/6.99 → 4.77/5.66 | 15.53/16.71 → 12.12/13.41 | 5+7 → 5+4 |
| Domain unblock | delete | 1.63/1.88 → 1.46/1.64 | 4.12/4.73 → 3.17/3.32 | 11.55/12.13 → 8.08/8.24 | 5+4 → 5+1 |
| Notification clear | bulk delete | 1.35/1.54 → 1.39/1.47 | 3.07/3.66 → 3.09/3.28 | 8.11/8.70 → 7.97/8.27 | 5+1 → 5+1 |
| Notification policy | read pipeline; AR mutation | 2.53/2.84 → 2.18/2.46 | 5.44/6.44 → 4.59/5.00 | 13.65/14.33 → 11.98/12.79 | 5+5 → 5+4 |
| Duplicate favourite | lookup/no-op | 5.31/8.09 → 5.12/7.57 | 11.86/13.27 → 11.81/13.34 | 31.70/38.30 → 31.58/38.44 | 5+19 → 5+19 |
| Plain status create | stock in both | 8.32/12.59 → 8.82/10.45 | 16.49/18.66 → 16.32/19.23 | 39.52/41.85 → 39.86/41.73 | 5+23 → 5+23 |
| Fresh favourite | extra preflight, stock write | 6.46/7.60 → 6.28/8.70 | 14.83/15.99 → 15.61/16.56 | 40.73/44.80 → 41.47/47.02 | 5+26 → 5+27 |
| Open local follow | stock in both | 5.72/8.38 → 5.68/8.05 | 14.19/21.52 → 13.71/16.59 | 39.68/42.07 → 39.30/42.51 | 5+26 → 5+26 |
| Reblog | stock in both | 10.52/29.12 → 10.02/15.37 | 22.83/29.87 → 23.07/27.93 | 59.67/92.09 → 60.38/68.50 | 5+40 → 5+40 |

**What the experiment supports:** There is no general write-side multiplier. At the socket, list removal saved about 0.44 ms at p50 and 443 allocated objects, with two fewer driver flights; at +1 ms it saved 2.68 ms. Domain unblock and tag unfollow each remove three flights and save about 3.4 ms at +1 ms. Empty-list delete goes the other way: one *more* flight and 0.83 ms slower at +1 ms, despite 123 fewer objects and a lower socket p50. Clear is effectively unchanged in this small inbox fixture. Policy update improves with the **same ten statements** but one fewer flight, by pipelining reads. Duplicate favourite shows negligible +1 ms benefit and doesn't write. Fresh favourite pays an extra lookup/flight; neither hot-write p50 nor noisy p90 changes in diagnostic stock paths prove optimization.

### Where the stock write time goes

Socket medians in ms, inclusive and **not additive**. Trips/uncached SQL and process allocation counts accompany the spans in the raw table. The auth span includes selected Doorkeeper/Rack::Attack calls; it is not omitted from the endpoint time.

| Stock request | Total | Controller | Auth | SQL | Validation | Model callbacks | Redis (calls) | Enqueue (calls) | Allocated objects |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Plain status create | 8.315 | 7.728 | 0.753 | 1.298 | 0.301 | 1.508 | 0.257 (20) | 0.026 (4) | 10,762 |
| Fresh favourite | 6.464 | 5.872 | 0.747 | 1.105 | 0.211 | 0.609 | 0.132 (10) | 0.008 (1) | 9,031 |
| Open local follow | 5.722 | 5.188 | 0.780 | 0.995 | 0.352 | 1.023 | 0.179 (18) | 0.012 (2) | 7,029 |
| Reblog | 10.523 | 9.983 | 0.705 | 2.309 | 0.390 | 1.979 | 0.234 (15) | 0.023 (4) | 14,641 |

At socket RTT there is substantial request and model work outside the measured SQL spans. For plain creation we observed 1.51 ms in model-callback spans, not 7.02 ms of “AR overhead”; that difference includes unisolated service and serialization work and overlaps with these other spans. At +1 ms, for the same stock plain-create request, the SQL-event sum is **31.86 ms** vs **39.52 ms** request p50 (not a disjoint accounting ratio). Fresh favourite, follow and reblog similarly reach SQL sums of **34.62, 34.33, 51.01 ms**. Measured enqueue intent and Redis calls were small on this fixture, which cannot price real queue transport, worker execution, or production Redis RTT.

Socket outer-PG transaction median: status create 0.88 ms (one per request); local follow 1.07 ms; List remove 0.11 → 0.16 ms per observed transaction. The native list remove/delete path observed an explicit row-lock result-to-transaction-end interval of **0.095/0.100 ms**; stock doesn't issue the equivalent explicit row-lock query, so this is not a measured stock lock saving. Status create and reblog observed Redis acquire-ack-to-release-ack intervals of **2.86/3.54 ms** stock; that includes protected app work and isn't lock wait. Implicit SQL/FK locks, thread/pool waits, DML lock holds and server acquisition were not directly measured.

### Four-client Puma control

One process and four threads on a private Unix socket; 4 fresh warm-ups and 30 measured requests per arm per case. Two quiet repeats with reversed arm order. Each writer/target had its own fixture, so this is independent concurrent writes, **not** conflict-heavy/shared-target traffic or a capacity number. The wrapper checks the clone per request and each client opens a local connection; these latencies aren't directly comparable to warmed Rack time.

| Fresh write | Stock req/s, runs 1 / 2 | Opt-in req/s, runs 1 / 2 | Stock → opt-in p50 range (ms) | Dispatch |
|---|---:|---:|---:|---|
| Plain create | 56.97 / 60.39 | 49.99 / 58.54 | 54.19–58.93 → 60.87–75.00 | 100% stock fallback |
| Favourite | 73.90 / 74.63 | 55.60 / 66.14 | 51.24–52.49 → 59.07–68.04 | Stock writes, opt-in existence preflight |
| Local follow | 99.07 / 100.64 | 102.64 / 99.57 | 42.10–44.09 → 40.08–44.18 | 100% stock fallback |
| Reblog | 48.60 / 52.62 | 52.96 / 45.22 | 63.10–64.18 → 59.88–73.78 | 100% stock fallback |

This is a guard/fallback control, not evidence of native write throughput. The four hot write mutations never used the new DML path. Raw p95/p99 and cleanup receipts: `evidence/write3-puma-{a,b}.jsonl`.

## Artifacts and reproduction

- [Separate draft PR #2](https://github.com/sam-saffron-jarvis/mastodon/pull/2), based on `qsql`; no changes to PR #1. [Published charts and the per-write CSV](https://github.com/sam-saffron-jarvis/mastodon/tree/qsql-bench-assets/phase3-writes). The `harness/` and `evidence/` paths below refer to the local spike directory; the public assets branch does not contain raw captures.

- `harness/summarize.py --ab evidence/ab.jsonl --samples 15 -o evidence/summary.json evidence/write3-timing-{0a,02a2,1a,0b,02b,1b}.jsonl`
- `harness/charts.py` renders calibrated per-RTT latency comparisons, uncertainty across runs, non-auth DB trips and allocations. Eligible optimized shapes and controls are physically separate charts. PNGs live under `~/Files/mastodon-qsql/phase3-writes/` and the fork's `qsql-bench-assets` branch.
- [qsql #2](https://github.com/SamSaffron/qsql/issues/2): checked Rails row hydration. [qsql #3](https://github.com/SamSaffron/qsql/issues/3): Rails-owned transaction lifecycle. No qsql feature PR or merge.
