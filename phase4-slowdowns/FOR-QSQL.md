# For qsql `writes-complete`

Phase 4 Mastodon runtime is pinned to qsql `531fbdaf1d3264b00693b69d70422cc7621c8af5`. Checked local `worktrees/qsql-writes-complete`: initially `19871dc`, then advanced independently to `ed6b094` during this spike. `9c2b11c` already reports acknowledged pipeline Syncs and `a9ce49f` adds an explicit Rails connection owner. The upstream remote didn't advertise `writes-complete` at the initial check. This is a handoff, not a change to that branch or a request to replace the current Mastodon pin without re-verifying.

## Candidate: don't build qsql statement events for an idle Rails bridge

At the pinned gem, `Qsql::Rails.install_notifications` unconditionally calls `Qsql.subscribe`. Its callback checks `ActiveSupport::Notifications.notifier.listening?(name)` and returns if nothing listens, but that is **after** `DB#exec` picks `instrumented_exec`, takes clocks, extracts row count, and allocates/freeze an `Event`. Pipeline similarly records per-entry clocks/events and synchronously dispatches them. `Qsql.diagnostics` is already false in production, and is a separate option. This is real per-statement work even with no external Rails listener; it is not evidence of a DB flight or proof it explains a measured slowdown.

A direct-socket local microbenchmark (`harness/gem_events.rb`, `evidence/gem-events.jsonl`) measured the bridge overhead with **no** Rails listener: scalar **6.056 → 6.817 µs** and **2 → 4 objects**; eight-statement pipeline **24.687 → 30.197 µs** and **73 → 89 objects**. These are medians of ten alternating 800-iteration batches, using warmed prepared `SELECT` and Ruby 4.0.10/YJIT. This isolates the real extra Ruby work, but at about 0.7 µs per statement it cannot account for observed multi-millisecond endpoint gaps.

A small gem change could let the Rails bridge cheaply express dynamic interest *before* starting clocks/event construction without affecting ordinary Qsql subscribers, named channels (`sql.qsql.*`), run-time subscribe/unsubscribe, or failure events. Test all three: no ActiveSupport listener, scoped custom-channel listener, and direct Qsql subscriber with no Rails listener. Measure separately with and without listeners (and successful/failed pipeline statements); use direct libpq traces to establish no wire change. Disabling all notifications in Mastodon would conceal existing subscribers and make instrumented A/B asymmetric; not recommended as an app fix.

## Candidate: distinguish prepare churn from normal libpq frames

The saved Phase 4 plans/wire are in `evidence/`. E.g. Home P1 stock sent 41 `Parse` messages but 82 real flights in one warmed capture: most parsing shares the same statement's Sync. `native-data` sent one Parse and 11 flights, native+auth zero Parse and seven flights. Clear uses 6 flights in both arms, despite different Parse counts. Do not infer LRU thrash from a `Parse` count alone. To establish an actual gem regression, correlate names/acks/reuse over a bounded repeated heterogeneous workload and measure close/describe Syncs separately. Phase 4 has not shown a warm qsql prepare-thrash defect.

## Database features and transaction semantics

One demonstrated application regression was empty-list delete's separate lock and membership read. Queue them as **ordered separate statements** in a qsql pipeline on the same Rails-owned transaction; one Sync removes the flight while PostgreSQL READ COMMITTED can acquire a fresh snapshot for membership after the lock wait. One CTE statement would reuse the old snapshot, potentially causing an FK-cascade bypass of the stock dependent-destroy lifecycle. No missing core SQL or pipeline primitive was needed. Do not benchmark transaction pooling by quietly changing transaction ownership or replay semantics.
