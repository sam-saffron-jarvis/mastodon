# Admin domain allow index: accepted opt-in path

`GET /api/v1/admin/domain_allows` now has an opt-in qsql path on Mastodon PR #1 (`8dfd62665`). Policy, auth checks, errors, link pagination, and stock defaults are unchanged. The data arm selects only the fields it needs and skips Active Record and ActiveModelSerializers object construction **for the result rows**. It does not remove AR auth or policy from the endpoint.

## Verification

The fixture was seeded additively on C2 before implementation. The original two-controller candidate `c20d8f3d` passed 216 stock A/A plus 432 A/B request pairs (native data and native data+auth), including 140 cursor fuzz cases, exact bytes and stable headers, expected dispatch, and 32 matched EXPLAIN ANALYZE BUFFERS plans. Opus 5.5 independently verified the implementation with local HTTP/PG/Valkey probes in UTC and Sydney. The narrowed integration SHA `8dfd62665` then passed 108 stock A/A, 216 A/B and 16 allow-only plans on C2. No fixture was reseeded.

## Performance

In-process Rack, Rack::Attack disabled, Ruby 4.0.10/YJIT, PostgreSQL on the same development host, fixture endpoint serving the first 100 allows. Two quiet 300-request samples per arm, with reversed arm order and separate warm libpq traces. The numbers below are ranges of the two p50s and two p90s in milliseconds, not pooled statistics. Extra RTT was measured over a private Unix relay with `SELECT 1`.

| Added DB RTT | Stock p50 / p90 | Native data + stock auth p50 / p90 | Native data + native auth p50 / p90 |
|---|---|---|---|
| Socket | 2.78–2.91 / 3.52–5.23 | 0.88–1.05 / 0.93–1.25 | 0.68–0.86 / 0.74–1.43 |
| +0.212–0.213 ms | 4.18–4.24 / 4.72–6.36 | 2.35–2.39 / 2.39–2.82 | 1.48–1.51 / 1.54–2.20 |
| +1.002–1.013 ms | 9.78–9.84 / 10.65–12.50 | 7.47–7.60 / 7.64–8.22 | 4.15–4.29 / 4.45–5.24 |

Warm wire flights were **6 → 6 → 3**, and p50 Ruby allocations were **11,465 → 2,857 → 2,482**. Both default and forward allow-list pages improved p50 and p90 in both repeats on all transports. The savings in the data-only arm are Ruby work, not a reduction in DB flights.

**Left on stock:** the separate admin domain block index. Its forward page was slower at p90 in the combined data/auth arm in two different test cells (socket run 1 +0.40 ms and +0.2 ms run 2 +0.56 ms). A faster default block page does not waive that gate. No author/independent claims extend to other admin reads or to production traffic.
