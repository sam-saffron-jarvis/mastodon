# Opt-in writes for ordinary local follows

The existing-options prototype started at `d9dd75851`; the fresh-follow
candidate starts at `0c704e5da`. `POST /api/v1/accounts/:id/follow` still uses the
normal authentication, authorization, `FollowService` policy and relationship
serializer. Both `QSQL_WRITE_EXPERIMENT=1` and `X-Qsql-Write: 1` are required.
This is not an Active Record–free request, and the default remains stock.

## Existing follow options

The option-update candidate only changes `show_reblogs`, `notify` or `languages` on an
existing follow from a local, unsilenced actor to an open local target. It uses
stock lookup, attribute casting, dirty checking and validation. `UPDATE` is by
the original row ID and touches only dirty options and `updated_at`. Omission
preserves a value; an empty language array is an explicit edit. The follow ID,
URI, creation time and counters do not change. A successful update invalidates
both relationship cache directions and then the actor's follow recommendations
after commit. No-op edits do not write or evict. A zero-row update after a
concurrent removal does not recreate the edge or evict caches. Unexpected write,
commit or post-commit errors propagate; there is no stock retry.

## Fresh open-local follows

A fresh follow is offered to the INSERT candidate only after the stock policy
and existing/pending checks and in the direct local branch: a local unsilenced
actor, an unlocked local non-ActivityPub target, normal rate limiting and no
bypass. Locked, silenced, pending and federated requests stay stock, as does
creation of a replacement row in the existing-follow branch. The same
native-write guards reject outer transactions, replica and read-only
connections. Unsupported insert shapes stay on the stock model save.

The candidate replaces only the model's single `INSERT … RETURNING id`. It
borrows the lease inside the stock `find_or_create_by!` transaction, without a
second transaction or an `ON CONFLICT` shortcut. Rails still owns validation,
URI generation, conflict recovery, rate-limit recording and rollback
compensation, both counter updates, and ordered commit invalidation of the
relationship and recommendation caches. A duplicate that reaches the unique
index uses Rails' existing winner lookup and option update; it is not charged
a second time. Validation can still reject a duplicate visible before INSERT.

The service still tracks interaction/feature usage and sets the first-follow
home-feed marker **before** persistence (even if validation or quota prevents a
commit). After a successful return from persistence it still schedules the
local notification, home merge and affected list merges in that order. The
candidate does not retry a failed or uncertain commit or a post-commit error.

`native.write_spike` reports `:account_follow` persistence dispatch, not
worker completion. Use `sql.qsql` labels `NativeGraphWriteQueries::InsertFollow`
and `NativeGraphWriteQueries::UpdateFollowOptions` to distinguish the writes.
An INSERT can report one returned row and still be rolled back by quota or a
later callback. A recovered insert conflict reports `:stock` dispatch; a
persistence exception does not emit a completed dispatch event.

## Follow-read diagnostic

An additional `QSQL_FOLLOW_READ_EXPERIMENT=1`, together with the two write
opt-ins above, enables read substitutions for the canonical, query-free,
cookie-free bearer `POST /api/v1/accounts/:id/follow` on the primary outside
an outer transaction. By itself, this opt-in retains stock request-body
handling, Doorkeeper authorization, last-use saves, user sign-in and target
lookup.

- Rack uses the existing typed token discriminator for throttle buckets. The
  controller independently reads the bearer/owner again; it does not trust
  the throttle snapshot or skip revocation, scopes or user checks. A missing
  Everyone role still uses stock bootstrap. This auth step cannot know the
  target's follow branch yet.
- For the open-local branch, the existing typed follow-existence query runs
  in the service's existing-edge check slot on the Rails writer. Block and
  domain checks, pending detection, and the post-activity first-follow
  check still execute in their original order. A negative existence read is
  not permission to bypass the persistence finder or uniqueness validation.
- Only after a successful native fresh insert and the normal notification,
  home and list scheduling does the response batch cold per-account maps on
  the writer. The stock relationship and domain cache phases, option
  overrides and REST serializer stay in place. A render failure does not
  retry the follow. Requires the normal unscoped writer for the typed reads.

This is **not zero AR**. Target lookup, policy reads, stale token/sign-in
tracking and the writer lease still use Rails. The binding blocker is the
`Follow` transaction: `find_or_create_by!` and its uniqueness recovery,
model validation and URI/options, quota recording and rollback compensation,
the two account counter writes and ordered `after_commit` invalidation are
one lifecycle. Moving only the INSERT to a standalone connection or handling
an ambiguous commit by retrying would violate that contract. Zero AR needs a
replacement for that transaction and its failure semantics, not another
read substitution. The read diagnostic does not attempt that replacement.

## Standalone fresh-follow persistence

`QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT=1` additionally opts the fresh
open-local API POST into an independent Qsql primary transaction. The two
existing write opt-ins are still required. Auth, policy, request handling,
first-follow tracking and service queues stay in their existing slots. Without
the standalone opt-in, the existing insert, option and read experiments
operate as before. Existing follows (including option edits), pending/locked,
silenced, federated, scoped, read-only, replica, and enclosing Rails
transaction cases are not standalone writes. The independent primary pool
must be configured. The standalone dispatch checks the pool configuration
and any already-leased Rails adapter without forcing an adapter checkout.
That guard does not remove the stock Rails reads or any lease held by auth
or policy. The optional typed response read still requires its own opt-in
and a successful native fresh insert.

`Account#follow!` retains its persistence finder and post-finder option
handling. A pair found there is not a create. On a miss, the same `Follow`
validation runs, including URI generation (the root-path UUID replaces the
`payloads` segment), the total follow cap, uniqueness and language checks.
The API retains its `RecordInvalid` response. A pair returned by validation's
read is invalid. Stock Rails can reuse a cached policy miss in that read; the
standalone writer leaves that query-cache context unchanged. If validation
passes and the insert hits the unique index anyway, a new finder runs after
rollback and applies options the stock way. No duplicate is inserted or
charged twice. The Rails uniqueness validator stays in place. With both
follow diagnostics enabled, its plain pair SELECT may use qsql and the real
Rails query cache, as described below. The standalone writer moves the
write transaction, not the `Follow` model or its validation chain.

Stock's rate callback runs **before** the counter callback, as pinned by the
existing rollback spec. The standalone order is INSERT, Redis rate record,
actor `following_count` upsert, target `followers_count` upsert, then COMMIT.
The upserts also handle missing stat rows and refresh any loaded stat from
the same transaction. The same limiter instance compensates a recorded charge
on a known rollback, including a server rejection of COMMIT. A potentially
committed outcome is not retried or compensated. The local `Follow` commit
callback chain runs only on acknowledgement, so it preserves the effective
relationship forward/reverse invalidations, then recommendation invalidation;
the local followers-hash callback is a no-op. Notification and home/list
merge intents are still scheduled by `FollowService` after persistence returns.

The standalone candidate is static-only; the committed-fixture
[`standalone_follow_write_spec.rb`](../spec/requests/api/v1/accounts/standalone_follow_write_spec.rb)
needs to be run on a suitable environment. In particular, a simulated lost
acknowledgement is not a transport fault-injection receipt. Neither this
candidate nor the insert-only baseline establishes rollout or performance
readiness.

## Additional boundaries when both follow diagnostics are enabled

With the read and standalone writer opt-ins together, only the canonical
bearer route can make these substitutions on the independent primary, and
only when the existing controller lookup has the complete local owner,
account and role. Missing Everyone still bootstraps on stock. Read-only,
scoped, leased or query-cached contexts that cannot safely use the independent
boundary retain stock behavior.

- The existing overdue last-use callback reuses the status-create typed
  update, including its token checks, dirty-field handling and post-commit
  streaming effect. This callback still runs before authorization/target
  lookup; it does not decide whether the target is eligible.
- At `set_account`, one typed query loads the local open account and its
  associated user. It declines existing or requested pairs, unavailable or
  moved accounts, and missing or ambiguous user associations; a miss returns
  to the stock finder, including its requested-deletion filter and errors.
  The normal approval and confirmation callbacks still run in that order.
  Neither the target nor the edge predicates are reused as an authorization
  snapshot for a later boundary: the service checks its own live inputs.
- If that target read was admitted, the open-local service can substitute
  typed reads at the original incoming-block, outgoing-block, local (nil)
  domain-block, existing and pending slots. An earlier branch still skips
  later checks. The first-follow predicate runs separately after activity
  tracking. The persistence finder still runs at its own checkpoint and can
  return a pair that arrived after the service checks. It does not replace
  create-time validation or the stock recovery finder after an insert conflict.
- The affected-list read still runs after notification and home enqueue, and
  it can see membership committed at either enqueue. The response retains the
  stock cache phases and options; a local target's empty domain set doesn't
  need a SQL read.
- These are fresh reads, not a combined snapshot. The separate connection is
  declined if a Rails adapter is already leased or the real Rails query cache
  is populated. A caller scope, loaded association, or enclosing transaction
  retains the applicable stock behavior. The global domain policy is unchanged.
- During the real `Follow#valid?` call, the actor can load its stat from the
  same standalone writer session. The reader attaches only for that
  validation pass and runs at the first `account.account_stat` access:
  after the original home-feed decision, persistence finder, and URI
  callback. The follow-limit validator still computes the cap and adds the
  original errors. A loaded association, caller scope, strict-loading
  account, Rails lease, or populated Rails query cache keeps the stock
  reader. On a miss, the stock accessor builds its unsaved default stat.
  The actor and target upserts still refresh loaded stat objects in place from
  `RETURNING`; the target is not preloaded for validation.

Pair uniqueness remains the Rails validator in its original callback order.
For a plain bigint pair, production boot compares the SQL and bind key from
an adapter-free Arel compiler with the real prepared Rails key. That proof
loads no follow rows and creates no request cache entries. During validation,
a genuine entry under that key—including a cached absence—goes through
Rails and emits its normal cached `sql.active_record` notification.

On a real cache miss, the validator can read the pair at the same callback
on the already-held, still-idle direct writer. The statement checks that it
sees the same plain table on the default primary session before reading the
pair; its result populates the exact Rails key when the request cache is
enabled. In this lane, `BEGIN` follows validation, so the pair read uses a
fresh statement snapshot rather than the write transaction's snapshot. The
stat and pair callbacks still run in their original order before INSERT.

If the boot proof is unavailable, a Rails adapter is already leased, or the
model, query or session doesn't qualify, the validator keeps the existing
Rails lease path. That path can still use the typed SELECT on the actual
Rails PostgreSQL session when compatible; otherwise Rails executes the read.
A direct-session mismatch falls back at the same validation callback without
replaying earlier callbacks. A live duplicate still raises validation;
a cached absence can still lead to an INSERT conflict and stock recovery.

The exact `71d1033c2` cold receipt had 4 Rails SQL events, 1 instantiation
event and 9 checkouts (parent 6/1/1). The old qsql pair check took a sticky
Rails lease, which later work reused. With the standalone pair read, Rails'
normal primary-key, column and default-attribute setup can borrow temporary
leases, and validation still performs a real SQL read. The grouped frames do
not give a per-kind count for each site; the checkout increase is not evidence
that all remaining work is schema setup. The validation-local lease does not
suppress any of it.

At `e020dff10`, the cold receipt is 3/0/5. The first application frames
for two SQL events are the `following?` guard and `Account#follow!`, not the
stock existence and finder blocks. The guard calls `Account#association` to
check `loaded?`: creating that association validates the reflection and can
read `Follow`'s cold primary key. `Account#follow!` builds the real association
scope before passing it to the finder; the owner predicate can read cold
columns and initialize attribute defaults. The finder guard compares the
relation's values (other than `create_with`) with the ordinary owner-filtered
`Follow` relation. It does not reject the ordinary association relation just
because it is a different relation object. Rails schema reads bypass the
relation query cache, so these metadata reads do not make that cache guard
decline. Both read phases keep their loaded, scoped and cached fallbacks.

In Rails 8.1 the stock association scope borrows a connection for
`AliasTracker.create`, even without joins. On a cold model, the owner
predicate can then borrow again for `_default_attributes` and its columns.
The standalone path lets those two operations share one temporary checkout
at `Account#follow!`'s original scope construction. It still builds the same
Rails relation and reads its actual schema. The lease ends before the finder
or the separate write transaction; neither the warm path's required alias
tracking nor the stock non-standalone scope changes.

For the plain `active_relationships` reflection, the two standalone service
predicates now inspect an existing association rather than constructing one
just to test `loaded?`. Loaded associations, nonstandard reflections, caller
scopes, and populated query caches keep their stock paths. The standalone
writer's admission check also inspects only an existing association. The
real Rails scope still constructs and validates the association at the
persistence checkpoint, so cold primary-key discovery can share the scope
checkout with column metadata. No key is declared or preloaded. This can
remove a checkout on a fresh write, but cannot remove that schema SQL while
Rails still builds and materializes `Follow` records.

The `insert` frame also includes a checkout with no Rails SQL. Rails' clock
helper borrows an adapter to learn its timezone. On the unleased, default-UTC
standalone writer, read the same UTC clock at the original INSERT checkpoint
without that borrow. An active adapter or explicit writer timezone still
uses Rails' helper. Timestamp truncation is unchanged.

Sign-in maintenance is unchanged. These changes do not establish zero AR
or strict performance. The anonymous request still takes stock auth after a
cheap bearer check; there is no follow-specific Rack allocation change here.

## Hybrid bearer composition

The `49569b7b0` hybrid can share the throttle's token read for the canonical
standalone follow opt-in. It uses the existing request query-cache marker:
the controller extracts its own credential and a cache clear or mismatch
returns to the independent lookup. The throttle never supplies owner policy.
For an owned token, the first controller `current_user` read resolves the
live owner and retains it for later callbacks. A missing Everyone role still
bootstraps on stock, and the standalone writer still requires a complete
local owner. Last-use tracking does not force a new owner read; if one has
not happened, it uses the normal token update. An unknown or ownerless token
needs neither an owner query nor a second token query when the marker is accepted. After accepting a miss,
the follow controller memoizes nil as Doorkeeper does: no `Lookup` object and
no repeated follow shape checks on later callbacks. The first callback still
validates the marker and credential, and the next request starts over. The
earlier non-standalone follow read opt-in remains independent.

The exact `4f8884239` follow baseline was 3 Rails SQL events, 0
instantiations, and 4 checkouts, with strict warm performance 6/8. The hybrid
composition addresses the two extra bearer trips, not the cold Rails
metadata. Verify the follow lane with the same Rack and committed-effect
decks, including the live duplicate and real-cache race controls with all
follow opt-ins. For cold attribution, record each event's existing
`schema`/`cached` classification and first gem frames; do not preload model
schemas separately in the probe.

## Follow metadata at production boot

With all three follow experiment flags enabled before boot, the Home boot
initializer also uses Rails' `load_schema` and `primary_key` for `Follow` on
the production writer lease. It loads only actual model metadata, not
follow rows, account associations, or request-cache entries. The existing
skip-boot settings apply. Unsupported writers and missing tables skip the
warmup, and a metadata connection or statement failure leaves normal lazy
Rails discovery available.

The exact `3e9992803` follow baseline had two schema SQL events and two
checkouts (2/0/2). The metadata warmup targets the two SQL events. The
boot-proven validator can remove its checkout on a genuine miss, but it
does not replace alias tracking during scope construction. A cache hit
still runs through the Rails validator and leased cache path.

## Provisional default admission

The default candidate uses the same standalone follow lane without a hint or
any of the three legacy write flags. Set `QSQL_FOLLOW_DEFAULT_WRITE=0` to turn
it off without changing explicit diagnostics or any other write endpoint.
Production uses the existing optional Follow metadata warmup before admitting
this lane. An unsupported writer, skipped warmup, or missing validator key
proof leaves it off.

The narrow request shape is a bearer `POST /api/v1/accounts/:id/follow` with
an exact raw `REQUEST_URI`, no query, cookies, mount prefix or method override,
and an empty body or at most 4096 bytes of buffered JSON follow options. JSON accepts
boolean `reblogs` and `notify`, string-array `languages`, and string `ref`.
Rails still parses and applies the options. Noncanonical transports stay on
stock in Rack. If Rails decodes an unsupported option shape, the controller
does not claim the snapshot. Requests carrying an explicit write/auth hint
keep their existing rules rather than entering this default lane.

Rack can supply only a path-bound token snapshot. The controller must claim
it through the real request-cache and credential checks; absent or invalid
snapshots go to stock Doorkeeper, not another native token lookup. The owner
is read at the first stock owner access and the target at `set_account`; no
owner, target or follow-policy decision is carried from Rack. Only a complete
local owner and a fresh open-local target can reach the standalone create.
Existing edits, pending and locked follows keep their stock paths. A decline
before writing can proceed through the service's normal fallback; after an
attempted write, errors propagate without replay.

This admission is provisional until the pinned diagnostic demonstrates zero
Rails SQL, instantiations and checkouts on the eligible fresh create, with
strict warm performance and committed-effect parity also checked.

## Evidence still needed

For the read diagnostic only static Ruby syntax and diff checks were
performed. The exact `f64721eb2` baseline passed 97 focused examples and
compared committed effects A/A and A/B with a native insert witness; neither
receipt covers this new read opt-in. The committed replay covered notification
and home enqueue intents, not list effects, worker completion, zero AR or
production admission. Before promoting this
candidate, run `spec/requests/api/v1/accounts/native_graph_follow_write_spec.rb`
with committed fixtures, then the adjacent stock account/follow/unfollow and
list membership specs. The focused assertions cover committed row shape and
timestamps, counters, rate-limit and cache ordering, first-follow Redis state,
notification and list/home scheduling, opt-in guards, validation and rollback,
a unique-index race, and failed or ambiguous commit handling.

Compare stock and opt-in on the writer with real concurrent requests and fault
injection at COMMIT (including a dropped acknowledgement). Verify actual
queued jobs and their notification and home/list effects when drained. A wire
or latency comparison needs the same request and workload in both modes; this
INSERT-only splice does not establish a latency gain. The earlier fullport
hot-graph response candidate (`f0d487f79`, reverted at `c4d07f2fb`) changed
reads, not writes. Neither it nor fullport v2's separate pending-edge
`FollowRequests` implementation proves fresh `Follow` parity.
