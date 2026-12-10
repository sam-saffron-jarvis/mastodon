# Reblog / unreblog HTTP-only committed replay

A is **true stock Mastodon v5.0.0** (`0406ba23be3de39ca5b0383ce83916e4b8645036`),
with no qsql gem. B is a separate clean checkout of the candidate's full commit
SHA, supplied by the operator. The only lockfile delta allowed is the canonical
qsql dependency at `f5b07b2312770e628ace30e947dd5cdf9821ada3`; the runner checks
the resolved bundles too. The deck commit is not the candidate.

This is a bounded committed-effect diagnostic, not a timing, default-admission,
or worker-completion deck. Four bodyless HTTPS Rack POSTs use one real synthetic
Doorkeeper bearer. The seed has a distinct local actor, a local public original,
preexisting counters, and warm token/user activity. There is no seeded boost and
no service call in place of an endpoint. The lanes isolate PostgreSQL, Redis
and the Ruby clock. PostgreSQL generates the real Snowflake ID from the save
transaction's clock and sequence.

| Step | HTTP | Committed postconditions |
|---|---|---|
| Fresh reblog | Boost wrapping the original, `1 / true` on the original | Own linked conversation and one kept boost. Actor and target counts `0 → 1`. Create webhook after the save, then counters, URI and local activity; local distribution, AP distribution, local author notification, then interaction activity. |
| Duplicate reblog | Same body bytes as fresh | No row writes, sequence burn, activity increment or enqueue. |
| Unreblog | Original, **`0 / false`** | Stock `destroy` predicts the post-worker count in the response only. The same boost is soft-discarded; both stored counters remain `1`. Update webhook and exactly `RemovalWorker[boost_id]` after commit. |
| Repeat before worker | Original, **`1 / false`** | No row writes or enqueue. The kept boost is absent, so stock returns the stored counter instead of predicting a decrement again. |

The independent SQL audit compares full before/after row images, exact row
operations, commit groups, counter and URI transitions, and the sequence census.
The journal compares all recorded Redis commands/replies and serialized Sidekiq
**enqueue intents** in order relative to visible commits; it blocks worker
consumption and does not write the actual queues. There are no worker steps,
federation deliveries, or undo implementation changes. A worker deck would
need a real queue and controlled consumer to verify hard deletion, exactly-once
counter decrement, and repeated removal.

The ordinary candidate arm (`d`) uses `--default` to require native dispatch
without either an environment flag or a request header. Without that runner
option, `d` sets `QSQL_REBLOG_AUTH_EXPERIMENT=1` and `X-Qsql-Write: 1`.
Fresh B must witness the shared Rack bearer snapshot,
fresh controller owner, typed reads, and exactly one successful unprepared `InsertGuarded`
returning one row, with no Rails status INSERT. Duplicate B may read but must
not insert. A kept boost is discarded by one typed update (no synthesized
counter change); stock still owns the discard transaction, callbacks and
worker enqueue. For an explicit negative
witness, `--no-header` keeps the flag on in `d` but omits the header and requires
the Rails INSERT on fresh creation and no native reblog dispatch. Run that
variant in a separate fresh fixture. Both variants compare A/A and the
cross-stage stock control before issuing candidate HTTP requests.

Raw receipts are retained privately. Beyond the pinned transport and Redis
normalizers, comparison substitutes only the boost ID (validated against the
lane wall-clock window and the committed row), its exact derived URI/URL,
validated dependent ETag/content length, and the account counter's validated
PostgreSQL `updated_at`. There are no generic row, header, Redis, JSON, or job
exclusions. The deck assumes UTC PG timestamps, no Chewy/FASP, no replicas, and
valid offline app bundles/assets. A refusal or mismatch is not parity: inspect
the private receipts; do not retry in mutated lanes or loosen the comparator.

## Static check (no services)

From the deck worktree, with `TOOLING_ROOT` set to the local `mastodon-qsql`
tooling root and Ruby 4.0.10 on `PATH` (or specified via `--ruby`):

```sh
python3 -B tools/reblog-http-replay/build.py "$TOOLING_ROOT" --check
```

The builder checks the pinned tooling bytes, exact corpus shape, and Bash,
Ruby and Python syntax. Staging writes only to a new private directory; this
deck never modifies `home/check.sh` or any shared tooling.

## Future operator only — do not run for static verification

Use the assigned v2 lease and its normal Unix-only/private-PG prerequisites as
`discourse`. `V2_TARGET` must be the assigned `mqsql-runner-N`. Set `STOCK_ROOT`
and `PORT_ROOT` to separate clean checkouts with frozen offline bundles and
built assets; set `PORT_SHA` to the candidate's full lowercase 40-hex commit
SHA. Keep staging and output outside both app source trees. Stop if the
operator pause marker is set.

```bash
set -euo pipefail
umask 077
: "${V2_TARGET:?assigned lease}" "${TOOLING_ROOT:?}" "${STOCK_ROOT:?}"
[[ ! -e "$TOOLING_ROOT/fullport/v2/PAUSE" ]]
STOCK_SHA=0406ba23be3de39ca5b0383ce83916e4b8645036
base=$(mktemp -d)
stage=$base/stage
python3 -B tools/reblog-http-replay/build.py "$TOOLING_ROOT" --stage "$stage" \
  --stock-root "$STOCK_ROOT" --stock-sha "$STOCK_SHA"
(cd "$stage" && sha256sum -c inputs.sha256)
ep=$stage/home/endpoints/reblog-http

run_reblog() {
  local label=$1 lanes=$2
  shift 2
  python3 -B "$stage/phase3-writes/harness/unix_only.py" \
    python3 -B "$stage/fullport/v2/fixture/clones.py" --source template0 --private-pg \
    --lanes "$lanes" --prepare "$ep/seed.sh" --timeout 900 -- \
    python3 -B "$stage/fullport/v2/replay/run_reblog.py" \
    --stock-root "$STOCK_ROOT" --stock-sha "$STOCK_SHA" \
    --clock 2026-12-09T00:00:00.123456Z --corpus "$ep/cycle.jsonl" --out "$base/$label" "$@" \
    > "$base/$label.fixture.log" 2>&1
}

# Select the desired invocation(s); each gets fresh DB and Redis lanes.
run_reblog aa a,b --aa-only
: "${PORT_ROOT:?}" "${PORT_SHA:?exact candidate commit}"
[[ $PORT_SHA =~ ^[a-f0-9]{40}$ ]]
run_reblog default a,b,c,d --port-root "$PORT_ROOT" --port-sha "$PORT_SHA" --default
run_reblog opt-in a,b,c,d --port-root "$PORT_ROOT" --port-sha "$PORT_SHA"
run_reblog no-header a,b,c,d --port-root "$PORT_ROOT" --port-sha "$PORT_SHA" --no-header
```

Verify `manifest.json` in each selected output and clean teardown in its
`*.fixture.log`. A/A needs `stages.aa = equal`. Each A/B also needs
`stages.ab = equal`, `stock_cross_stage_control = equal`, and the expected
header mode and ordered `reblog_witness` in arm `d`. Focused candidate specs
are `spec/requests/api/v1/statuses/reblogs_spec.rb` and
`spec/requests/api/v1/statuses/reblog_auth_experiment_spec.rb` if present.
