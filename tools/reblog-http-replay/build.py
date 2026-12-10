#!/usr/bin/env python3
"""Validate or stage the fixed HTTP-only deck; never starts any service."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

sys.dont_write_bytecode = True
import expectations as deck

HERE = Path(__file__).resolve().parent
REPLAY = 'fullport/v2/replay/'
BUNDLE = 'home/endpoints/reblog-http/'


def replace(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f'changed replay anchor: {before!r}')
    return text.replace(before, after, 1)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def derive(tooling):
    files = {}
    for line in (HERE / 'upstream.sha256').read_text().splitlines():
        digest, relative = line.split('  ', 1)
        data = (tooling / relative).read_bytes()
        if sha(data) != digest:
            raise ValueError(f'unreviewed upstream tooling: {relative}')
        files[relative] = data

    corpus = (HERE / 'cycle.jsonl').read_bytes()
    expected = [{'name': 'local-boost-cycle', 'steps': [dict(kind='http', method='POST',
        path=f'/api/v1/statuses/{deck.TARGET}/{action}', headers={'authorization': 'Bearer synthetic-reblog-http'}, body=None)
        for action in ('reblog', 'reblog', 'unreblog', 'unreblog')]}]
    if [json.loads(line) for line in corpus.splitlines()] != expected:
        raise ValueError('unexpected reblog corpus')

    worker = files[REPLAY + 'worker.rb'].decode()
    worker = replace(worker, "require_relative 'effects'\n", "require_relative 'effects'\nrequire_relative '../../../home/endpoints/reblog-http/witness'\n")
    worker = replace(worker, "    Guard.check!((explicit - ['DistributionWorker']).empty?, 'unknown enabled fixture worker')",
                     "    Guard.check!(explicit.empty? && steps.size == 4 && steps.all? { |step| step.dig('input', 'kind') == 'http' }, 'only four HTTP steps and no workers')")
    worker = replace(worker, "    Guard.check!(path.start_with?('/api/v1/', '/api/v2/'), 'not a local API request')",
                     "    Guard.check!(input['method'] == 'POST' && input['body'].nil? && %r{\\A/api/v1/statuses/7303/(?:un)?reblog\\z}.match?(path) &&\n"
                     "                 input['headers'] == { 'authorization' => 'Bearer synthetic-reblog-http' }, 'not a pinned reblog request')")
    anchor = "    opts['CONTENT_LENGTH'] = data.bytesize.to_s\n"
    worker = replace(worker, anchor, anchor + "    opts['REQUEST_URI'] = path\n    opts['HTTP_X_QSQL_WRITE'] = '1' if ENV['V2_REBLOG_HEADER'] == '1'\n")
    anchor = "    database = ENV.fetch('V2_DB_ACTUAL')\n"
    worker = replace(worker, anchor, '''    flag, header = ENV.values_at('QSQL_REBLOG_AUTH_EXPERIMENT', 'V2_REBLOG_HEADER')
    Guard.check!((arm == 'd' && [[nil, nil], ['1', '1'], ['1', nil]].include?([flag, header])) ||
                 (arm != 'd' && flag.nil? && header.nil?), 'wrong reblog mode for fixture arm')
''' + anchor)
    worker = replace(worker, '        verify_runtime!\n', '        verify_runtime!\n        ReblogHttpWitness.install!\n')
    worker = replace(worker, '      result = nil\n', '      result = witness = ar_counts = nil\n')
    worker = replace(worker, '        result = session ? session.capture(ordinal, &action) : action.call',
                     '        result, witness, ar_counts = ReblogHttpWitness.capture(&action)')
    worker = replace(worker, "'result' => result, 'effects' =>", "'result' => result, 'witness' => witness, 'ar_counts' => ar_counts, 'effects' =>")

    # The legacy audit used a permanent Rails lease just for identity checks.
    # Keep the independent observer for the entire replay instead. Release
    # only the boot-time lease in the private process, before recording HTTP.
    effects = files[REPLAY + 'effects.rb'].decode()
    effects = replace(effects, '    def transaction(&block) = @raw.transaction(&block)',
                      '    def transaction_open? = @raw.transaction_status != PG::PQTRANS_IDLE\n    def transaction(&block) = @raw.transaction(&block)')
    effects = replace(effects, '      @audit = Audit.new(AuditConnection.new, nil)',
                      '      @audit_connection = AuditConnection.new\n      @audit = Audit.new(@audit_connection, nil)')
    effects = replace(effects, '      @db = ApplicationRecord.lease_connection\n      assert_database!', '''      ApplicationRecord.connection_pool.with_connection(prevent_permanent_checkout: true) do |adapter|
        @db = adapter
        assert_database!
      end
      @db = @audit_connection
      assert_database!
      ActiveRecord::Base.connection_handler.clear_active_connections!(:all)
      @audit.idle!''')
    effects = replace(effects, '      super\n    end\n\n    def jobs(items)', '      super.tap { @audit.idle! }\n    end\n\n    def jobs(items)')

    run = replace(files[REPLAY + 'run.py'].decode(), "WORKERS = {'DistributionWorker'}", 'WORKERS = set()')
    run = replace(run, 'from datetime import datetime\n', 'from datetime import datetime, timezone\n')
    anchor = 'EFFECTS = '
    run = replace(run, anchor, f"sys.path.insert(0, str(PROJECT / {BUNDLE!r}))\nimport expectations as reblog\n\n" + anchor)
    anchor = '    fixture_root, lanes = fixture(args.aa_only)\n'
    run = replace(run, anchor, f'''    check(args.stock_sha == reblog.STOCK and (PROJECT / {BUNDLE + 'stock-sha'!r}).read_text() == args.stock_sha + '\\n',
          'requires the exact true-stock SHA staged for schema load')
    check(args.aa_only or reblog.EXACT_SHA.fullmatch(args.port_sha), 'supply the candidate full commit SHA')
    check(not args.aa_only or not (args.no_header or args.default), '--no-header or --default requires a candidate arm')
    check(args.clock == reblog.CLOCK and not args.allow_worker and not args.stock_trace_summary,
          'requires the pinned reblog clock and HTTP-only mode')
''' + anchor + '''    check(all(lane['DB_HOST'] == str(fixture_root / 'pg') and lane['DB_USER'] == 'mqv2_fixture_app' for lane in lanes.values()),
          'requires owned private PostgreSQL')
''')
    anchor = '    steps, corpus_sha = corpus(args.corpus, set(args.allow_worker))\n'
    run = replace(run, anchor, f'''    check((PROJECT / {BUNDLE + 'stock-root'!r}).read_text() == str(stock) + '\\n',
          'stock checkout differs from staged schema source')
    check(port is None or reblog.candidate_lock_matches((stock / 'Gemfile.lock').read_bytes(), (port / 'Gemfile.lock').read_bytes()),
          'candidate lock must differ from stock only by canonical qsql')
''' + anchor)
    run = replace(run, anchor, anchor + f"    check(corpus_sha == '{sha(corpus)}', 'wrong reblog corpus')\n")
    anchor = 'def transcript(path, arm, steps, redis_socket=None, *, redis_window=None, evidence=None):'
    run = replace(run, anchor, anchor.replace('evidence=None', 'evidence=None, db_wall=None, opt_in=False'))
    anchor = '    for row, step in zip(entries, steps, strict=True):\n'
    run = replace(run, anchor, '    state, reblog_witness, reblog_ar = {}, {}, {}\n' + anchor +
                  "        witness = row.pop('witness', None)\n"
                  "        counts = row.pop('ar_counts')\n"
                  "        check(set(counts) == {'sql', 'instantiation', 'checkout'} and all(type(n) is int and n >= 0 for n in counts.values()), 'invalid AR counts')\n"
                  "        reblog_ar[step['index']] = counts\n")
    anchor = "            row['result'] = response(result)\n"
    run = replace(run, anchor, '''            try:
                reblog.verify(row, opt_in, witness, state, db_wall)
            except ValueError as error:
                raise ReplayRefusal(f'{arm}:{step["index"]}: {error}') from None
            reblog_witness[step['index']] = witness
''' + anchor)
    anchor = '    return [boot, *entries, complete]'
    run = replace(run, anchor, "    if evidence is not None:\n        evidence['reblog_witness'] = reblog_witness\n        evidence['reblog_ar'] = reblog_ar\n" + anchor)
    anchor = "                command = [sys.executable, str(PROJECT / GUARD), 'ruby', str(HERE / 'worker.rb'), arm,"
    run = replace(run, anchor, "                env.update(ES_ENABLED='false', ALLOW_NOPAM='true')\n"
                  "                opt_in = arm == 'd' and not args.no_header\n"
                  "                if arm == 'd' and not args.default:\n                    env['QSQL_REBLOG_AUTH_EXPERIMENT'] = '1'\n"
                  "                if opt_in and not args.default:\n                    env['V2_REBLOG_HEADER'] = '1'\n"
                  "                started = datetime.now(timezone.utc)\n" + anchor.replace('worker.rb', 'worker_reblog.rb'))
    anchor = '                check(proc.returncode == 0,'
    run = replace(run, anchor, '                finished = datetime.now(timezone.utc)\n' + anchor)
    run = replace(run, 'redis_window=(run_id, first, last), evidence=proof)',
                  'redis_window=(run_id, first, last), evidence=proof, db_wall=(started, finished), opt_in=opt_in)')
    anchor = "                bundles[arm] = proof['bundle']\n"
    run = replace(run, anchor, anchor + "                check(reblog.bundle_matches(arm, bundles[arm], bundles['a']), 'wrong canonical qsql or changed common bundle identity')\n"
                  "                print(f\"Reblog ActiveRecord {arm}: {json.dumps(proof['reblog_ar'], sort_keys=True)}\", flush=True)\n")
    run = replace(run, "'db_role': proof['role'], 'redis_run_id'", "'db_role': proof['role'], 'reblog_witness': proof['reblog_witness'], 'reblog_ar': proof['reblog_ar'],\n"
                  "                    'db_wall_window': [started.isoformat(), finished.isoformat()], 'redis_run_id'")
    run = replace(run, "'observer': arm in traced", "'observer': arm in traced, 'reblog_env': arm == 'd' and not args.default,\n                       'reblog_header': arm == 'd' and not args.no_header and not args.default")
    run = replace(run, 'normalizer=VERSION,', "normalizer=VERSION + '+reblog-http-v2',")
    anchor = "    parser.add_argument('--aa-only', action='store_true')\n"
    run = replace(run, anchor, anchor + "    reblog_mode = parser.add_mutually_exclusive_group()\n"
                  "    reblog_mode.add_argument('--no-header', action='store_true', help='force opt-in mode without its header; require stock dispatch')\n"
                  "    reblog_mode.add_argument('--default', action='store_true', help='require native dispatch without environment flags or headers')\n")
    run = replace(run, "('run.py', 'worker.rb', 'effects.rb', 'normalize.py')",
                  "('run.py', 'run_reblog.py', 'worker.rb', 'worker_reblog.rb', 'effects.rb', 'normalize.py')")
    anchor = '    seed = hashlib.sha512('
    run = replace(run, anchor, f"    meta['files'].update({{name: digest((PROJECT / name).read_bytes()) for name in\n"
                  f"                          ({BUNDLE + 'expectations.py'!r}, {BUNDLE + 'witness.rb'!r}, {BUNDLE + 'seed.sql'!r}, {BUNDLE + 'seed.sh'!r},\n"
                  f"                           {BUNDLE + 'stock-sha'!r}, {BUNDLE + 'stock-root'!r})}})\n" + anchor)
    files[REPLAY + 'run_reblog.py'] = run.encode()
    files[REPLAY + 'worker_reblog.rb'] = worker.encode()
    files[REPLAY + 'effects.rb'] = effects.encode()
    for filename in ('cycle.jsonl', 'seed.sql', 'seed.sh', 'expectations.py', 'witness.rb', 'upstream.sha256'):
        files[BUNDLE + filename] = (HERE / filename).read_bytes()
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tooling_root', type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--check', action='store_true', help='validate sources and syntax in memory only')
    mode.add_argument('--stage', type=Path, help='write private payload to a new directory; do not execute it')
    parser.add_argument('--stock-root', type=Path, help='clean stock checkout used only by the future seed script')
    parser.add_argument('--ruby', default='ruby', help='Ruby executable for -c only')
    parser.add_argument('--stock-sha', help='full true-stock commit SHA, required with --stage')
    args = parser.parse_args()
    if args.stage and (not args.stock_root or args.stock_sha != deck.STOCK):
        parser.error('--stage requires --stock-root and the full true-stock --stock-sha')
    if args.check and (args.stock_root or args.stock_sha):
        parser.error('--stock-root and --stock-sha are only valid with --stage')
    files = derive(args.tooling_root.resolve(strict=True))
    for name, data in files.items():
        if name.endswith('.py'):
            compile(data, name, 'exec')
        elif name.endswith('.rb'):
            subprocess.run([args.ruby, '-c'], input=data, check=True, stdout=subprocess.DEVNULL)
        elif name.endswith('.sh'):
            subprocess.run(['bash', '-n'], input=data, check=True)
    if args.stage:
        stock = str(args.stock_root.resolve(strict=True))
        if re.search(r'[\r\n]', stock):
            parser.error('invalid stock checkout path')

        def git(*argv):
            return subprocess.check_output(['git', '-C', stock, *argv], text=True, timeout=20).strip()

        if (git('rev-parse', '--show-toplevel') != stock or git('rev-parse', 'HEAD') != args.stock_sha or
                git('status', '--porcelain=v1', '--untracked-files=all')):
            parser.error('--stock-root must be a clean checkout of the supplied exact SHA')
        files[BUNDLE + 'stock-root'] = (stock + '\n').encode()
        files[BUNDLE + 'stock-sha'] = (args.stock_sha + '\n').encode()
        args.stage.mkdir(mode=0o700, exist_ok=False)
        for name, content in sorted(files.items()):
            target = args.stage / name
            target.parent.mkdir(parents=True, exist_ok=True)
            with target.open('xb') as stream:
                stream.write(content)
            if name.endswith('/seed.sh'):
                target.chmod(0o700)
        (args.stage / 'inputs.sha256').write_text(''.join(f'{sha(value)}  {name}\n' for name, value in sorted(files.items())))
    print('Pinned reblog corpus and replay sources checked; no services run')


if __name__ == '__main__':
    main()
