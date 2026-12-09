# Standalone favourite-create experiments

## Zero-AR request diagnostic (hybrid default candidate)

Pinned hybrid base: `9e3f7bcbf3258c6cf9ae40ad7d1dc4b12f6bbd82`.
Pinned favourite source: `29b82699daa07063591d3d21cb773a2fe624683c`.

The isolated default candidate selects the hybrid when
`QSQL_FAVOURITE_CREATE_ZERO_AR_EXPERIMENT` is unset. Set it to `0` to turn
this path off or to `1` to retain the opt-in (requires `X-Qsql-Write: 1`).
The opt-in composition pin is `cb380009513e0f2e1070b1de1359a8dcbcbbabdc`;
it requires both opt-ins. For a stock comparison also leave the repository-only
flag below unset. This targets a bodyless and queryless bearer `POST` to a
canonical `/api/v1/statuses/:status_id/favourite` with no cookie and an
ordinary public local root. It requires an independent primary writer,
boot-loaded model metadata, and Chewy disabled. Non-plain graphs (including
silent mentions), moved profiles and text requiring entity-cache lookups are
not admitted. Session/sign-in maintenance and other stock fallbacks can still
use AR. The zero target is for SQL, instantiation
**events**, and checkouts; the path still hydrates Rails model objects for
policy and AMS.

The steps are:

1. Rack reads only a token snapshot for throttling on the exact route, with
   the hybrid base's Doorkeeper configuration, model scope, primary writer and
   query-cache guards. The controller consumes it only for the same path and
   extracted credential while its marker is the sole entry in the same active
   cache. Otherwise it uses ordinary Doorkeeper, not a separate native lookup.
   It reads the owner on demand and keeps the stock callbacks and last-use
   boundary. A missing Everyone row is resolved lazily by the existing typed
   status-create bootstrap at the first actual role read. The owned target
   read returns the kept status and separately classifies standalone
   eligibility. A confirmed miss returns 404 without a second status read.
   An existing unsupported status goes through stock `show?` on that same
   row; an unavailable typed read still uses the stock lookup. `show?` stays
   before Doorkeeper scopes and `require_user!`, and the author is read at
   the first policy access. `favourite?` reads its own block inputs before
   the fused raw-pair lookup.
2. The admitted miss uses the existing guarded insert/counter transaction.
   After an acknowledged commit, it runs the existing FASP, Trends, local
   notification and activity effects in order. The read needed by Trends is
   lazy and occurs at its stock decision point. Duplicates have no create
   effects and use the same independent render read, without treating the
   earlier raw-key hit as proof of the current flag. No insert, commit or effect
   failure re-enters the stock action or retries the write.
3. After a duplicate lookup or after create effects, recheck the serializer
   graph and read current counters and relationship flags. A just-inserted row
   is not proof that it still exists at render time. A newly unsupported graph
   can take the normal AMS read path, without replaying any effects.

Runner evidence at `cce4dc02d`: fresh and duplicate requests both use **0/0/0**
AR SQL/instantiation events/checkouts, with 10/10 response, token and actual
queue parity, equal committed PostgreSQL/Redis/ordered enqueue replay, and
73 focused examples passing. The strict warm gate is only 7/10: an unknown
bearer and an ownerless token each add one trip and statement; the anonymous
request allocated more than stock. `dea4e75aa` added the early anonymous exit;
this composition preserves it. The hybrid now replaces the old throttle and
controller token reads with the single guarded token snapshot. An external
commit does not replace a live token-cache entry, but an invalidated cache
forces the controller back to stock. The owner is never read by throttling.
These are design expectations, not new runner results.

The viewerless status-and-author batch (`cc3b79744`) passed all 10
steady-state cases, but `255851c70` showed that suspending the author between
status lookup and policy changed the stock 404 into 422. The current experiment
loads the status first, then resolves its author at the first policy access.
It also keeps the initial owned block check after author availability. The
hybrid changes neither of those checkpoints, the separate `favourite?` block
read, nor the post-effect/duplicate render reads. The one-token saving is
intended to recover the cost of the late viewerless author read, not bypass it.
The opt-in pin has no independent cold, parity or performance receipt.

The no-hint default parent `2aa7bec657a76ff06a413f4858da6c2a0407d11a` was
reported at 0/0/0 for fresh requests, 10/10 response parity with equal
committed replay, 44/44 Home and 50/50 focused examples. Unknown and ownerless
matched stock at 3/3 trips/statements, and anonymous passed. Strict warm was
8/10: concealed went from 6 to 7 and missing from 4 to 5. The one-read
follow-up adapts bookmark `7ee879059976ecabfb9976bdd4c80f1cf52de4f6` to remove
that second status lookup while preserving the separate author read. The
new pin still needs an exact no-hint receipt.

### Exact-pin acceptance before rollout

Evaluate the opt-in composition and the separate default candidate at their
exact revisions, against the exact stock comparator used by the existing
suite. In particular the default candidate must be measured without the
experiment flag or request header. Prior source receipts do not qualify either
pin. Require all of the following, without any exceptions:

- Strict warm 10/10: no request shape may regress in allocations, PostgreSQL
  trips, or statements. Include anonymous, unknown bearer and ownerless
  requests, not just successful writes.
- Cold fresh and warm fresh/duplicate paths retain 0/0/0 Active Record SQL,
  instantiation events and checkouts, with the same accounting boundaries.
- Response, token/last-use, and actual queue parity, including the author
  suspension between status lookup and show policy (404 for owned and
  ownerless requests), token/cache and owner timing, and write/queue failure
  behavior. Committed PostgreSQL, Redis and ordered enqueue replay must agree.
- Focused request, throttle and callback coverage passes, including stock
  fallbacks outside the exact route and the default-off override.

Likely blockers: the shared token removes a read, but its JSON decoding and
cache-marker overhead may still cost allocations on viewerless requests.
A present status still requires the separate late author read. Fresh requests
retain separate early/late block checks, graph admission and recheck, the
insert/counter transaction, and post-effect render/relationship reads. A
newly cold cache or model metadata, cache invalidation, and ownerless token
last-use on its stock branch can still add work. The one-read follow-up has
not been run; the default step remains a candidate, not a rollout approval.

## Repository-only opt-in (previous diagnostic)

This is a local opt-in with a follow-up to `23445e0db`. Both
`QSQL_FAVOURITE_CREATE_EXPERIMENT=1` and `X-Qsql-Write: 1` are required.
Set `QSQL_FAVOURITE_CREATE_ZERO_AR_EXPERIMENT=0` when isolating this diagnostic
on the default candidate. The older `qsql-favourite` flags do not select it. It only handles a canonical,
bodyless and queryless bearer `POST /api/v1/statuses/:status_id/favourite`
without cookies, with a local actor and an ordinary public local root. Posts
with a content warning or sensitive flag, replies, boosts, polls, and posts
with media, mentions, tags, tagged objects, cards or quotes stay on the
existing writer. Unfavourite, inbound Likes, and all other callers are unchanged.

“Standalone” refers to the lookup and write on an independent qsql lease,
not an Active Record-free request. The existing status load, `show?`,
Doorkeeper/scopes, user checks and token tracking run unchanged. The service
still checks `favourite?` before looking up the raw pair, and still renders via
the normal REST serializer after effects. There is no bookmark auth exception
or other auth change. The follow-up does not change auth or rendering.

Admission and the raw-key lookup now share one read-only statement on the
standalone lease. A rejected target returns no row, an admitted miss returns a
row with no favourite ID, and an admitted hit returns the existing favourite.
The association checks still include silent mentions. An admitted miss still
goes through the original guarded INSERT in a separate transaction; an insert
by another writer in between is not converted into a successful duplicate.

An existing row has no create effects. On a miss, the same repository insert
and counter statements run in one transaction, with the same missing-stat,
clamping and duplicate-error behavior. Only after an acknowledged commit does
the repository enqueue FASP (if enabled); the service then registers trends,
enqueues the stock local notification and increments activity, in that order.
Chewy-enabled requests stay on the Rails-owned transaction: a synchronous
index strategy may need to see the uncommitted row after the counter change.
Replicas, non-primary/read-only configurations and enclosing Rails transactions
also stay on stock. No failure at insert, commit, or during later effects sends
the request back to the stock writer. PostgreSQL and Redis/Sidekiq are still not
atomic; if commit succeeded but its acknowledgement or a later effect failed,
a later request sees the existing row and does not replay the missing effects.

## Repository-only evidence

At `eb97cc017`, combining admission and the duplicate lookup removed one
trip/statement in the fresh and duplicate warm shapes compared with
`23445e0db`. The prior receipt reports 9/9 Rack/queue parity and equal
committed A/A and A/B replay, but first-request AR SQL / instantiation events /
checkouts remained 35/13/28. Those results apply only to that opt-in and
revision; the zero-AR diagnostic needs its own cold, parity, and performance
receipts before any default can be considered.
