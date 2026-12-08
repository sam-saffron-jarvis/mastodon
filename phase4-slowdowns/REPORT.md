# Phase 4: where qsql adds work in Mastodon

[Single PR #1](https://github.com/sam-saffron-jarvis/mastodon/pull/1) contains both reads and writes. The original 35 write commits were fast-forwarded without rewriting operation history. GitHub automatically marked the superseded draft #2 merged into `qsql`; [its comment](https://github.com/sam-saffron-jarvis/mastodon/pull/2#issuecomment-7509486747) points here. No merge command or upstream merge occurred. The gem is pinned to `531fbdaf1d3264b00693b69d70422cc7621c8af5`.

## Raw inventory

The indexed tables are the inventory: they retain the exact deltas, repeat, latency quantile, transport, arm order and dispatch where available. Do not pool a one-off browser trace, warm in-process Rack measurements, and bounded Puma throughput. A positive observed delta is not necessarily a reproducible regression.

| Source | Inventory and explanation | High-signal example |
|---|---|---|
| Phase 1 | [Raw comparisons](phase1-inventory.tsv), [method and flagged cases](PHASE1.md) | Maxpipe socket p50 15.82 ms vs regular qsql 15.11 ms (+0.71), despite 7 vs 11 flights. Both still far faster than stock (86.40 ms). |
| Phase 2 + hashtag follow-up | [Raw comparisons](phase2-inventory.tsv), [method and flagged cases](PHASE2.md) | Four-entry outbox at socket 6.41 → 6.57 ms in run 2; p90/p99 slower at socket and +1 ms both repeats. Hashtag `any` native drifted +0.3–0.9 ms after the previous required-tag fix. |
| Browser demo | [31 exact pairs](demo-inventory.tsv), [method and route-level readout](DEMO.md) | Take-1 Home P2 +111.292 ms under Puma, with **stock data**, not the native Home loader. Release take-2 includes 9 nonnegative Puma rows; account/relationships/announcements/suggestions plus a cached instance route. |
| Write spike | [420 Rack and 8 Puma comparisons](writes-inventory.tsv), [method and classifications](WRITES.md) | 254/420 Rack comparisons have p50 or p90 at least stock; 24 of those were actual native writes. Fresh favourite/bookmark and list deletion carried additional flights across repeats. |

`PHASE1.md` and `PHASE2.md` also retain a screen for high remaining latency given low flight count. This is a triage rule, not a claim that RTT predicts SQL execution, Ruby serialization, caches or GC.

## Evidence and fixes

Matched current-pin profiles are in the local Phase 4 workspace’s `evidence/`: `p4-all-write-{before,after}.jsonl` (each covers all 70 write shapes), `p4-b2-{auth,federation,hashtags,polled}.jsonl`, `p4-maxpipe.jsonl`, the two demo attempts, and `p4-instance-warm.jsonl`. [Before](trace-diff-before.tsv) and [after](trace-diff-after.tsv) statement diff tables flatten the diagnostic captures. Diagnostic Rack replays are separate from the quiet measurements. The trace counts actual frontend Query + Sync against backend ReadyForQuery and reconciles Query + Execute calls. It reports Parse/Describe/Close separately; a Parse message need not cost its own trip. `EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)` replays eligible bound SELECTs on a read-only session; credential and original write statements get plan-only EXPLAIN. Replaying re-plans the query and doesn't reproduce the cached plan or pipeline scheduling. StackProf wall/object runs are separate from wire capture and report frame hits (not a disjoint phase accounting or exact allocations). Neither bind values nor raw wire bytes leave the runner.

| Contour | Wire, plan or Ruby finding | Decision |
|---|---|---|
| Fresh favourite | Exactly 31 → 32 flights when opted in at the baseline. `SELECT EXISTS ... FROM favourites` runs before Rails' own `SELECT favourites.*`; auth, Rails DML and serializer work still run. Duplicate stays at 24 flights either way. | Removed the speculative lookup; keep stock validation, auth, lifecycle and result for both shapes; old phase-1 favourite experiment is separate and unchanged. |
| Empty-list delete | 10 → 11 baseline; stock does dependency load and `DELETE`, qsql did `FOR UPDATE`, membership `EXISTS`, and `DELETE` in separate flights. | Pipeline the lock and membership probes in the Rails-owned transaction. Ordered distinct statements preserve READ COMMITTED's fresh snapshot after the lock wait; a one-statement CTE is not equivalent. |
| Notification clear/dismiss | Clear runs one `DELETE` on the same account index: six request flights either way, qsql has fewer observed Parse/object samples. Dismiss stays ten flights with a scoped read and Rails reconciliation. | Clear's tiny or mixed deltas are not an extra query. Dismiss cannot drop stock destroy/reconciliation. |
| verify_credentials | Native still rehydrates the presentation and runs `FollowRequests` after independent profile extras. Baseline 9 / 7 / 3 stock/data-only/data+auth flights on the default polled fixture; this particular sparse fixture has no extras to fold the count into. | Batch the same count in the extras group. This only saves a trip on requests with an active extras batch. Verify a rich shape separately. |
| WebFinger / actor / markers | WebFinger 1 → 1 with shared serializer and few objects to avoid. Actor 6 → 5, mostly common stock serializer. Markers 6 → 6 data-only, 6 → 2 with native auth; marker rows are a small indexed lookup either way. | Don't treat these as big data-path speedups. The remaining costs include auth and serialization, not just PostgreSQL. |
| Auth/cache-hit demo | Rack::Attack looks up a token for rate-limit buckets. Stock controller can get a query-cache hit; native controller still issues the joined token/owner query. Reusing the early row fails the existing revocation-between-middleware-and-controller case. | No speculative auth merge. [Source and local race/token tests](AUTH.md). Phase 4 read diagnostic timing bypasses Rack::Attack, so it cannot be used to explain away the cached instance's +1 demo flight. |
| Take-1 Home P2 | The +111.292 ms Puma spike was stock rendering with native auth. Warm exact-cursor replay on that old revision did not reproduce a stable penalty. The supported take-2 path measured 78.735 → 26.809 ms and 57 → 8 flights. | Historical outlier unlocalized. Do not claim a new fix caused the take-2 gain. |
| Home maxpipe | Warm P1/P2 native-max traces: seven flights vs regular native-data eleven; maxpipe's first flight materializes a dependency graph/profiles and creates provisional formatter/relationship inputs before final hydration. | Reuse verified status and account wrappers, still two data flights. Wall timings are separate from StackProf. In equal 25-request profiles, object samples fell 73,431→71,179 (P1) and 74,429→72,280 (P2); ordinary native stayed about 70–72k. |
| Hashtag `any` | Earlier bound selector comparison: 0.319 ms / 241 shared hits before rewrite vs 1.475 ms / 2,882 hits after, for a single matched replay. PostgreSQL chose a different join path; required `all` branch was not used. | **Unchanged.** The unbounded per-tag LATERAL plan regressed a hot + hidden tag mix. The bounded frontier fixed that mix but its generic fallback still did more work on skewed/filtered cases. [312 plan replays and reopening criteria](HASHTAG-OPTIONS.md). |
| Outbox continuation | 27 flights in each baseline arm. Old Rails `preload_collection` and the shared serializer still issued association loads, including three independent self-reply queries. | Batch the self-replies in the existing unsigned page SQL, saving three literal flights. Signed fetches and the rest of the serializer stay stock. |

`Qsql.diagnostics` is disabled in production. The installed Rails qsql bridge still creates events before discovering there is no ActiveSupport listener. A warmed microbench isolated about **0.76 µs and two Ruby objects per scalar** (or **5.51 µs / 16 objects per eight-statement pipeline**); this is real overhead but too small to explain the multi-millisecond gaps. See [FOR-QSQL.md](FOR-QSQL.md). The traces do not establish warm prepared-LRU churn.

### Post-fix protocol and effects (candidate `66573f2e`)

| Case | Stock flights | Old opt-in | New opt-in | Change verified |
|---|---:|---:|---:|---|
| Fresh favourite | 31 | 32 | 31 | No qsql probe before the stock service. |
| Duplicate favourite | 24 | 24 | 24 | One stock lookup; no slower side route for a no-op. |
| Fresh bookmark | 29 | 30 | 29 | Exact stock `find_or_create_by!`, including validation and boost normalization. |
| Duplicate hashtag follow | 9 | 10 | 9 | Stock on create in both first/duplicate cases. Unfollow remains qsql. |
| Empty list | 10 | 11 | 10 | Lock the ownership lookup, load members once, then scoped qsql delete in the same transaction. |
| Populated list | 11 | 15 | 11 | Reuse the already loaded members in Rails' dependent destroy, rather than paying for a failed native transaction and a second stock one. |
| Invalid policy | 9 | 8 (warm wire); 8 vs 7 historical proxy | 9 | Stock enum assignment path; valid policy still batches the reads. The live pipeline contour distinguishes warm prepare state from the timing proxy. |
| Notification clear | 6 | 6 | 6 | Same single indexed delete; no follow-up fix necessary. |
| Four-entry unsigned outbox | 27 | 27 | 24 | Batch up to five self-replies per Note into the existing page SELECT; three fewer independent query+Sync pairs. Signed path stays stock. |

The counts are literal libpq flights in matched socket captures; the invalid-policy line also shows the Phase 3 timing proxy because the two did not agree on direction. The old hybrid path materializes a transaction before assignment but pipelines the reads: in the warmed wire capture that saves one flight versus cold stock preparation, while noisy historical driver proxies saw one extra. The revert gives byte/effect parity and avoids using a hybrid read to service a guaranteed assignment error; it **does not** prove a warm flight win or a repeatable endpoint speedup for that negative case. The first list experiment used a pipeline before the later one-transaction solution; both commits are retained to show their different purposes. Merging lock and membership into one SQL statement would break the concurrency fence, so the final implementation keeps the two statement snapshots while eliminating the separate preflight transaction. The parent lock is now held longer on the populated native-admitted path (through dependent callbacks and Redis cleanup); a high-contention win is not established.

Executed `EXPLAIN (ANALYZE, BUFFERS)` for the locked list lookup, membership load and actual scoped delete (rolled back on a local disposable fixture). The lock and delete used `lists_pkey` and the child load used the existing `(list_id, account_id)` index. See `evidence/list-delete-analyze.log`. Retained C2 unsigned outbox's new bounded query was 0.060 ms / 16 shared hits in its bound replay; the local custom/generic runs showed three reply subplan loops for the four-item page (`evidence/explain_outbox.txt`). These timings are query-replay diagnostics, not request p50s. Reordered `verify_credentials` uses the same SQL; the real default fixture still measures 9 / 7 / 3 flights, since it has no profile extras. A focused rich profile spec proves one shared Sync for both extras and the count.

The candidate passed 70/70 primary, 72/72 supplemental, and 114/114 seeded write cases, in **both** stock A/A and stock/candidate A/B. The supplemental mode covers a real remote follow intent and changing single marker; the appended fuzz cases cover list/enum validation, Unicode titles, followed write idempotency and marker values. A/B dispatch counts are 21, 22, and 48 respectively, not DML provenance (populated list still uses Rails DML). All effect-clone cleanup checks returned zero. [Independent Opus 5.5 reviews](REVIEW.md) are separate from those runtime checks.

The matched read matrix passed **137 cases** (polled, statuses, federation and hashtags, plus auth/Home/notifications/context/account statuses); a separate **52-case Home** run included pagination fuzz and the explicit ordinary, maxpipe and sequential arms. These are exact body/status/header Rack comparisons under the current read fixture, not a rerun of every historical version or a new browser capture.

### What remains at or above stock (and why)

- **No extra SQL flight found:** notification clear and WebFinger already do one data statement in either lane. Notification dismiss must run the same scoped lookup plus Rails destroy/reconciliation. Stock marker data read is also one trip; separate native auth is where the marker gains come from. The same-trip controls can be slower on individual percentiles; there is no structural DB speedup to claim.
- **Required semantics, not accidental extra work:** Rack::Attack and controller native auth cannot safely reuse the earlier token row. Cached instance data doesn't bypass OAuth bookkeeping, so the cached route can pay the extra executed token SELECT. No auth change ships. Signed outboxes, expensive graph/status writes, and other unsupported actions remain stock. Treat equal SQL + mixed repeat timings as parity in work, not a promise of zero nanoseconds overhead.
- **Read variance not attributed:** the take-1 Home P2 spike is historical stock rendering with native auth, not an identified qsql regression. On the current pin a matching API replay (not the same browser cookie/cache or TLS path) passed status/body/headers and showed **63 → 7** actual DB flights. Of 26 unique flagged demo URLs, 25 were profiled in all three arms with the standard API replay. The 26th (`/api/v2/instance`) needed the verified demo assets and a request-process private warmed response cache: it then matched at HTTP 200 and **0 flights in all three arms** (`evidence/p4-instance-warm.jsonl`). That control bypasses Rack::Attack and does not recreate the browser session’s 1→2 auth contour. For the profiled exact URLs, account show generally removed four flights with both gates, announcements retained the same data trip count with data-only, and suggestions removed ten total flights with both gates. The archived one-off Puma and browser gaps remain visible in [the TSV](demo-inventory.tsv).
- **Plan tradeoff not yet resolved:** hashtag `any` remains unchanged. The bounded frontier candidate has real improvements when it can prove a complete prefix, but costlier generic fallback plans on sparse/skewed/filtered cases. No substitute that never regresses was demonstrated. A full rewrite of the remaining federation association preloads, or further optimisation of authorization and serializer behavior, is not part of this handoff.
- **Profile/measurement limits:** we did not reproduce every historical browser cache and cold prepare state, and p90/p99 outliers do not establish added work without a matched mechanism. A timing-only data sample is not CPU attribution; performance here is fixture- and protocol-specific. Detailed per-request explanation status is in [the phase inventories](#raw-inventory) and differential wire/SQL/StackProf artifacts.

## Quiet before / after results

Two repeats per point, reversed first-arm order. The current pin is `66573f2e087abf231ddcbc0aba2a2ffc9ef98077`. Reads used warmed in-process Rack with Rack::Attack bypassed, **120 observations per arm/case/repeat** (same before/after; the historical Phase 2 runs had 300 and are not pooled). Writes used the original 70-case clone panel, original 15 observations per arm/case/repeat, Rack::Attack on and effects transport blocked. Read relay calibrations were 0.2099–0.2125 ms and 0.9906–1.0147 ms; new write calibrations were 0.2096–0.2125 ms and 0.9992–1.0149 ms. The [machine-readable table](before-after.csv) keeps both per-run stock controls, timings, sample counts and raw evidence references. Charts by RTT: reads ([socket](phase4-reads-0.png), [+0.2 ms](phase4-reads-02.png), [+1 ms](phase4-reads-1.png)); writes ([socket](phase4-writes-0.png), [+0.2 ms](phase4-writes-02.png), [+1 ms](phase4-writes-1.png)).

**p50** (ms): each cell is **stock on the after run / opt-in before / opt-in after**. Ranges are the two observed repeat estimates, not intervals.

| Request | Socket | +0.2 ms | +1 ms |
|---|---:|---:|---:|
| Fresh favourite (stock mutation) | 6.06–6.34 / 6.28–6.54 / 6.24–6.35 | 14.99–15.53 / 15.53–15.71 / 14.82–15.04 | 40.17–40.79 / 41.47–41.50 / 40.19–40.50 |
| Fresh bookmark (stock mutation) | 5.91–6.11 / 5.92–5.97 / 5.20–6.11 | 14.26–14.51 / 14.22–14.68 / 14.14–14.36 | 37.45–38.36 / 38.90–39.04 / 37.58–38.24 |
| Duplicate hashtag follow (stock) | 2.26–2.26 / 2.18–2.48 / 1.99–2.21 | 4.88–4.94 / 5.13–5.32 / 4.91–4.95 | 12.17–12.20 / 13.36–13.50 / 12.19–12.33 |
| Empty-list delete | 1.77–1.80 / 1.53–1.64 / 1.56–1.67 | 4.50–4.51 / 4.47–4.57 / 4.50–4.53 | 12.58–12.61 / 13.43–13.45 / 12.60–12.69 |
| Populated-list delete (Rails DML) | 1.94–2.05 / 1.93–2.09 / 1.79–2.01 | 4.95–5.01 / 5.96–6.03 / 5.03–5.11 | 13.79–13.87 / 18.16–18.37 / 14.02–14.17 |
| Invalid policy (matched 500) | 2.57–2.61 / 2.19–2.49 / 2.49–2.63 | 4.67–4.67 / 4.50–4.57 / 4.90–4.95 | 10.37–10.38 / 11.09–11.17 / 10.76–11.05 |
| Notification clear | 1.37–1.48 / 1.38–1.43 / 1.18–1.21 | 2.99–3.21 / 3.09–3.09 / 3.10–3.12 | 8.09–8.10 / 7.97–7.98 / 7.89–8.02 |
| Unsigned outbox continuation | 6.76–7.41 / 5.98–6.08 / 5.99–6.21 | 13.20–13.38 / 12.43–12.98 / 11.41–11.56 | 37.03–37.71 / 36.72–37.00 / 32.35–32.80 |
| Unsigned actor | 1.53–1.74 / 1.35–1.43 / 1.37–1.62 | 2.83–3.00 / 2.68–2.73 / 2.46–2.59 | 8.29–8.47 / 7.21–7.34 / 7.18–7.34 |
| WebFinger | 0.61–0.64 / 0.51–0.52 / 0.54–0.62 | 0.86–0.88 / 0.77–0.84 / 0.83–0.85 | 1.82–1.84 / 1.76–1.88 / 1.78–1.92 |
| Markers, data-only | 0.91–0.92 / 0.77–0.78 / 0.76–0.78 | 2.46–2.54 / 2.17–2.33 / 2.27–2.31 | 7.64–7.64 / 7.34–7.35 / 7.39–7.40 |
| Verify credentials, sparse | 1.92–2.04 / 1.07–1.24 / 1.08–1.25 | 4.16–4.25 / 1.79–1.98 / 1.84–1.97 | 12.19–12.22 / 4.73–4.82 / 4.78–4.81 |
| Home P1, maxpipe | 92.16–92.26 / 15.75–15.79 / 14.89–15.20 | 112.16–112.28 / 17.52–17.61 / 16.27–16.64 | 181.02–182.53 / 23.17–23.84 / 23.01–23.56 |
| Home P2, maxpipe | 88.39–89.55 / 15.29–15.50 / 15.58–15.85 | 106.70–107.39 / 17.33–17.34 / 17.04–17.50 | 170.47–171.29 / 23.86–24.53 / 23.05–23.68 |
| Hashtag ANY, unchanged | 76.40–77.04 / 17.85–17.87 / 17.99–18.06 | 88.16–89.40 / 21.16–21.27 / 21.06–21.29 | 129.17–131.04 / 31.82–32.17 / 31.63–32.35 |

**p90** (ms): each cell is **stock on the after run / opt-in before / opt-in after**. Ranges are the two observed repeat estimates, not intervals.

| Request | Socket | +0.2 ms | +1 ms |
|---|---:|---:|---:|
| Fresh favourite (stock mutation) | 10.52–12.24 / 8.46–8.91 / 8.70–12.55 | 21.34–28.42 / 16.56–29.10 / 16.34–25.14 | 45.24–46.38 / 47.02–55.64 / 41.44–52.63 |
| Fresh bookmark (stock mutation) | 12.53–13.78 / 14.85–18.00 / 7.91–14.04 | 23.37–24.77 / 20.23–26.68 / 21.18–24.47 | 40.77–40.80 / 51.65–52.01 / 40.89–48.05 |
| Duplicate hashtag follow (stock) | 2.39–2.76 / 2.85–3.70 / 2.26–2.35 | 5.24–5.73 / 5.65–5.83 / 5.10–5.40 | 12.33–12.56 / 13.91–14.42 / 12.60–14.97 |
| Empty-list delete | 2.07–2.21 / 1.92–5.32 / 1.87–1.91 | 5.11–5.61 / 4.65–4.69 / 4.72–4.94 | 13.82–14.31 / 14.10–14.43 / 13.15–14.03 |
| Populated-list delete (Rails DML) | 2.21–2.42 / 3.40–4.15 / 2.21–2.43 | 5.53–5.59 / 6.80–6.82 / 5.32–5.49 | 14.11–16.17 / 19.31–19.61 / 14.54–17.41 |
| Invalid policy (matched 500) | 2.84–3.01 / 2.68–2.81 / 3.01–3.87 | 5.19–5.51 / 5.17–5.38 / 5.39–5.42 | 10.99–11.17 / 12.95–13.15 / 11.05–11.93 |
| Notification clear | 1.55–1.77 / 1.47–1.48 / 1.38–1.53 | 3.41–3.65 / 3.23–3.39 / 3.33–3.59 | 8.36–9.09 / 8.27–9.31 / 8.57–10.00 |
| Unsigned outbox continuation | 10.03–10.13 / 8.57–9.54 / 8.62–9.77 | 16.39–16.64 / 14.77–15.51 / 14.33–14.81 | 41.32–42.25 / 40.49–40.76 / 35.78–36.40 |
| Unsigned actor | 2.33–2.66 / 2.39–2.93 / 2.97–3.02 | 3.92–3.94 / 3.58–3.89 / 3.90–4.14 | 9.20–10.07 / 8.32–9.24 / 8.30–8.32 |
| WebFinger | 0.68–0.69 / 0.65–0.66 / 0.66–0.73 | 0.90–0.94 / 0.88–0.93 / 0.88–0.93 | 1.93–2.50 / 2.16–2.27 / 2.14–2.47 |
| Markers, data-only | 1.46–1.70 / 1.09–1.23 / 0.92–1.17 | 2.81–2.91 / 2.60–2.72 / 2.47–2.47 | 8.03–8.18 / 7.62–7.64 / 7.68–8.37 |
| Verify credentials, sparse | 2.72–3.07 / 1.20–1.55 / 1.41–1.50 | 4.90–5.10 / 2.41–4.12 / 2.00–2.10 | 12.76–13.14 / 4.85–6.05 / 5.74–5.92 |
| Home P1, maxpipe | 105.08–148.34 / 20.11–20.74 / 19.38–19.68 | 130.68–139.61 / 20.63–23.91 / 19.42–20.44 | 198.09–200.78 / 26.89–30.67 / 28.17–29.72 |
| Home P2, maxpipe | 100.31–103.96 / 17.37–20.24 / 20.13–20.74 | 120.08–120.73 / 20.92–22.88 / 21.42–22.13 | 185.24–185.37 / 26.73–28.21 / 26.37–26.65 |
| Hashtag ANY, unchanged | 104.35–140.81 / 23.01–23.96 / 23.01–27.45 | 102.43–116.65 / 26.87–26.88 / 25.37–26.85 | 141.37–142.12 / 36.84–39.20 / 38.46–39.74 |

The clearest +1 ms improvement was removing four flights from **populated-list delete** (opt-in p50 range 18.16–18.37 → 14.02–14.17 ms, stock 13.79–13.87); it is much closer to stock, not faster than it. Fresh favourite and bookmark, duplicate hashtag follow, and empty-list delete lost the expected extra calls and converged toward stock. Invalid policy now takes precisely the stock route, but its after p50 still sat above stock at both delayed points; exception/runtime work and lane-to-lane drift were not isolated to one remaining loader. The outbox's **three fewer flights** paid off across both delayed repeats; socket before→after ran flat to slightly slower despite the cheaper wire/allocated-object profile. Maxpipe P1 allocation sample hits improved ~3%; P2 socket stayed slower than its old maxpipe p50, and maxpipe remained a tradeoff against the ordinary strategy, not a universal replacement. The tied or slightly slower same-trip and stock fallback rows remain visible in the CSV rather than excluded.

See [REPRO.md](REPRO.md) and the local `evidence/` directory for exact replay entrypoints, raw per-request samples, p50/p90 inputs, analyst diff and plan receipts. Phase 4 does not claim a new full historical browser run, throughput improvement for native mutations, or a guarantee that each native percentile beats stock.

### Four-client Puma, stock-write control

The same four independent first-write cases ran with four clients and 30 measured samples per arm/case/run (two reversed runs). All mutations still used stock DML. There was no real enqueue or worker execution. Req/s below, `run A / B` (latency p50/p95/p99 in the [A](evidence/p4-puma-after-a.jsonl) and [B](evidence/p4-puma-after-b.jsonl) receipts).

| Route | Before stock | Before opt-in | After stock | After opt-in |
|---|---:|---:|---:|---:|
| Plain status | 56.97 / 60.39 | 49.99 / 58.54 | 57.68 / 59.94 | 57.72 / 56.34 |
| Fresh favourite | 73.90 / 74.63 | 55.60 / 66.14 | 73.63 / 54.78 | 64.09 / 65.71 |
| Local follow | 99.07 / 100.64 | 102.64 / 99.57 | 93.03 / 101.01 | 99.29 / 96.52 |
| Reblog | 48.60 / 52.62 | 52.96 / 45.22 | 52.29 / 52.47 | 51.79 / 51.34 |

Fresh favourite is now on the same mutation and SQL path without its speculative lookup; the direction relative to current stock changed between repeats, and stock itself fell sharply in the second pair. This is not a throughput win claim. All Puma leases completed and verified clone cleanup.
