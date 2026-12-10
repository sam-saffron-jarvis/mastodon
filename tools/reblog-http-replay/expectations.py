"""Stock reblog HTTP invariants and narrow, validated replay substitutions."""
import base64
from datetime import datetime, timedelta, timezone
import hashlib
import json
import re

STOCK = '0406ba23be3de39ca5b0383ce83916e4b8645036'
QSQL = 'f5b07b2312770e628ace30e947dd5cdf9821ada3'
QSQL_ORIGIN = 'https://github.com/SamSaffron/qsql'
QSQL_LOCK = f'''GIT
  remote: {QSQL_ORIGIN}
  revision: {QSQL}
  ref: {QSQL}
  specs:
    qsql (0.2.0)
      pg (>= 1.5)

'''.encode()
QSQL_DEPENDENCY = b'\n  qsql!\n'
EXACT_SHA = re.compile(r'[0-9a-f]{40}')
CLOCK = '2026-12-09T00:00:00.123456Z'
STAMP = CLOCK.removesuffix('Z')
ACTOR, AUTHOR, TARGET = 7301, 7302, 7303
ORIGIN = 'https://mastodon.qsql.test'
ROW_SHAPES = {
    1: [(1, 'conversations', 'INSERT'), (1, 'statuses', 'INSERT'), (1, 'conversations', 'UPDATE'),
        (2, 'account_stats', 'UPDATE'), (3, 'status_stats', 'UPDATE'), (4, 'statuses', 'UPDATE')],
    2: [], 3: [(1, 'statuses', 'UPDATE')], 4: [],
}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def candidate_lock_matches(stock_lock, port_lock):
    # Do not waive lock equality across the rest of the dependency graph.
    return (port_lock.count(QSQL_LOCK) == port_lock.count(QSQL_DEPENDENCY) == 1 and
            port_lock.replace(QSQL_LOCK, b'', 1).replace(QSQL_DEPENDENCY, b'\n', 1) == stock_lock)


def bundle_matches(arm, bundle, stock_bundle):
    qsql = [spec for spec in bundle if spec['name'] == 'qsql']
    if arm != 'd':
        return not qsql
    if len(qsql) != 1 or (qsql[0]['source'], qsql[0]['origins'], qsql[0]['revision']) != ('git', [QSQL_ORIGIN], QSQL):
        return False

    def other_specs(specs):
        # Per-checkout install paths can differ; all other recorded identity
        # fields, including the non-qsql Git tree hashes, must agree.
        return [{k: v for k, v in spec.items() if k != 'realpath'} for spec in specs if spec['name'] != 'qsql']

    return other_specs(bundle) == other_specs(stock_bundle)


def encode(value):
    return json.dumps(value, ensure_ascii=True, allow_nan=False, separators=(',', ':'))


def in_lane(at, window):
    return window[0] - timedelta(seconds=1) <= at <= window[1] + timedelta(seconds=1)


def update(before, after, **changes):
    require(after == before | changes, 'unexpected columns changed in committed row')


def urls(boost_id):
    return (f'{ORIGIN}/ap/users/{ACTOR}/statuses/{boost_id}/activity',
            f'{ORIGIN}/users/reblog_http_actor/statuses/{boost_id}/activity')


def expect_dispatch(index, opt_in, witness):
    auth = 'NativeApiAuthQueries::'
    reads = 'NativeReblogReadQueries::'
    expected = []
    if opt_in:
        expected += [[auth + 'RequestToken'], [auth + 'StatusCreateOwner']]
        if index <= 2:
            expected += [[reads + 'Target'], [reads + 'Author']]
            expected += [['NativeStatusCreationQueries::QuoteBlockingPair']] * 2
            if index == 1:
                expected += [['NativeReblogWriteQueries::InsertGuarded', False, 1, None]]
        else:
            expected += [[reads + 'OwnedBoost']]
            if index == 3:
                expected += [['NativeReblogWriteQueries::DiscardBoost', False, 1, None]]
    elif index == 1:
        expected += [['rails-status-insert']]
    require(witness == expected, f'missing, extra, or misordered guarded dispatch: {witness!r}')


def committed_rows(raw, index, state, window):
    require([tuple(row[:3]) for row in raw] == ROW_SHAPES[index], 'unexpected committed row operations')
    rows = [[json.loads(image) if image is not None else None for image in row[3:]] for row in raw]
    if index == 1:
        (_, conv), (_, boost), (conv_before, conv_after), (actor_before, actor_after), (stat_before, stat_after), (uri_before, uri_after) = rows
        boost_id = boost['id']
        require(type(boost_id) is int and 0 < boost_id < 2**63 and
                in_lane(datetime.fromtimestamp((boost_id >> 16) / 1000, timezone.utc), window),
                'boost ID does not carry a Snowflake time from this lane')
        require(all(boost[k] == v for k, v in dict(account_id=ACTOR, reblog_of_id=TARGET, local=True, visibility=0,
                text='', deleted_at=None, uri=None, conversation_id=conv['id'], created_at=STAMP, updated_at=STAMP).items()),
                'wrong committed boost pre-URI row')
        require(conv['id'] != 7304 and conv_before == conv and conv['parent_status_id'] is None and
                conv['parent_account_id'] is None, 'boost did not create its own conversation')
        update(conv_before, conv_after, parent_status_id=boost_id, parent_account_id=ACTOR)
        require(actor_before['account_id'] == ACTOR and actor_before['statuses_count'] == 0 and
                actor_before['last_status_at'] is None and stat_before['status_id'] == TARGET and stat_before['reblogs_count'] == 0,
                'wrong account/target counter baseline')
        stamp = actor_after['updated_at']
        require(re.fullmatch(r'20\d\d-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?', stamp) and
                in_lane(datetime.fromisoformat(stamp).replace(tzinfo=timezone.utc), window),
                'account counter updated_at did not come from this lane')
        update(actor_before, actor_after, statuses_count=1, last_status_at=STAMP, updated_at=stamp)
        update(stat_before, stat_after, reblogs_count=1, updated_at=STAMP)
        require(uri_before == boost, 'URI update did not target the committed boost')
        update(uri_before, uri_after, uri=urls(boost_id)[0])
        state.update(boost_id=boost_id, kept=uri_after.copy())
        # Mutate comparison receipts only; the raw private JSONL is retained.
        actor_after['updated_at'] = '<validated-db-wall-time>'
        conv_after['parent_status_id'] = '<boost-id>'
    elif index == 3:
        (before, after), = rows
        require(before == state['kept'], 'unreblog did not update the same kept boost')
        update(before, after, deleted_at=STAMP, updated_at=STAMP)
    if rows:
        for event, images in zip(raw, rows, strict=True):
            for field, image in enumerate(images, 3):
                if image is None:
                    continue
                if event[1] == 'statuses':
                    image['id'] = '<boost-id>'
                    if image['uri'] is not None:
                        image['uri'] = urls('<boost-id>')[0]
                event[field] = encode(image)


def sequence_effects(sequences, index):
    changes = {}
    for name, ((old, was_called), (new, is_called)) in sequences.items():
        if (old, was_called) != (new, is_called):
            require(is_called and new >= old, 'sequence regressed')
            changes[name] = new - old + (not was_called)
    want = {f'public.{name}_id_seq': 1 for name in ('account_stats', 'conversations', 'statuses')} if index == 1 else {}
    require(changes == want, 'wrong sequence consumption for boost cycle')


def queue_and_activity(ordered, index, boost_id):
    mark, seen = 0, []
    for event in ordered:
        if event[0] == 'commit_mark':
            mark = event[1]
        elif event[0] == 'job_batch':
            require(len(event[1]) == 1, 'expected one job per batch')
            job = json.loads(event[1][0])
            seen.append((mark, job['class'], job['queue'], job['args'].copy()))
            # The entire typed job envelope remains in the comparison.
            job['args'] = ['<boost-id>' if type(arg) is int and arg == boost_id else arg for arg in job['args']]
            event[1][0] = encode(job)
        elif event[0] == 'redis' and event[1] == 0:
            for (op, *args), _ in event[3]:
                if args and isinstance(args[0], str) and args[0].startswith(('activity:statuses:local:', 'activity:interactions:')):
                    seen.append((mark, op.lower(), args[0].rsplit(':', 1)[0]))
    expected = {
        1: [(3, 'TriggerWebhookWorker', 'default', ['status.created', 'Status', boost_id]),
            (6, 'incrby', 'activity:statuses:local'), (6, 'expire', 'activity:statuses:local'),
            (6, 'DistributionWorker', 'default', [boost_id]),
            (6, 'ActivityPub::DistributionWorker', 'push', [boost_id]),
            (6, 'LocalNotificationWorker', 'default', [AUTHOR, boost_id, 'Status', 'reblog']),
            (6, 'incrby', 'activity:interactions'), (6, 'expire', 'activity:interactions')],
        2: [], 3: [(1, 'TriggerWebhookWorker', 'default', ['status.updated', 'Status', boost_id]),
                   (1, 'RemovalWorker', 'default', [boost_id])], 4: [],
    }
    require(seen == expected[index], 'wrong ordered enqueue / activity effects or commit boundary')


def http_response(result, index, state):
    require(result['status'] == 200 and result['headers']['content-type'].startswith('application/json'),
            'not a successful JSON endpoint response')
    raw = base64.b64decode(result['body_b64'], validate=True)
    body = json.loads(raw)
    if index <= 2:
        boost_id = state['boost_id']
        uri, url = urls(boost_id)
        require((body['id'], body['uri'], body['url'], body['visibility'], body['account']['id']) ==
                (str(boost_id), uri, url, 'public', str(ACTOR)), 'wrong reblog response wrapper')
        original = body['reblog']
        if index == 1:
            state['fresh_body'] = raw
        else:
            require(raw == state['fresh_body'], 'duplicate response was not byte-identical to fresh')
        normalized = raw
        # Substitute only the validated wrapper values, preserving every other
        # byte of the original representation (including nested target/headers).
        for key, value, replacement in (('id', str(boost_id), '<boost-id>'), ('uri', uri, urls('<boost-id>')[0]),
                                        ('url', url, urls('<boost-id>')[1])):
            token = encode(key).encode() + b':' + encode(value).encode()
            require(normalized.count(token) == 1, 'ambiguous generated value in the response')
            normalized = normalized.replace(token, encode(key).encode() + b':' + encode(replacement).encode(), 1)
        if 'etag' in result['headers']:
            etag = lambda content: f'W/"{hashlib.sha256(content).hexdigest()[:32]}"'
            require(result['headers']['etag'] == etag(raw), 'unexpected body ETag')
            result['headers']['etag'] = etag(normalized)
        if 'content-length' in result['headers']:
            require(result['headers']['content-length'] == str(len(raw)), 'invalid response content length')
            result['headers']['content-length'] = str(len(normalized))
        result['body_b64'] = base64.b64encode(normalized).decode('ascii')
    else:
        original = body
    # Stock destroy predicts the post-worker count only when it finds a kept boost.
    count = original['reblogs_count']
    require((original['id'], original['account']['id']) == (str(TARGET), str(AUTHOR)) and
            type(count) is int and count == (0 if index == 3 else 1) and
            original['reblogged'] is (index <= 2) and original['reblog'] is None,
            'wrong original/predicted count or reblogged flag')


def verify(row, opt_in, witness, state, window):
    index = row['index']
    expect_dispatch(index, opt_in, witness)
    effects = row['effects']
    committed_rows(effects['database']['rows'], index, state, window)
    sequence_effects(effects['database']['sequences'], index)
    queue_and_activity(effects['ordered'], index, state['boost_id'])
    require(not effects['media'], 'reblog wrote media')
    http_response(row['result'], index, state)
