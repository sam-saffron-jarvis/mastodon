# Hashtag ANY decision: keep the existing selector

Leave hashtag ANY unchanged at the matched Phase 4 timing pin `66573f2e087abf231ddcbc0aba2a2ffc9ef98077`. Its native hashtag selector and routing match `aa91294be`; do not fold either scratch commit into the timed changes. Keep the optimization open. Neither candidate passed the retained-fixture profile and quiet request gate.

## Why not admit either candidate?

- **Unbounded per-tag lateral (`64a3007e2`):** one hot eligible tag plus a very large mostly hidden tag forces the latter stream to scan even after enough globally ordered results exist. The local interleaved case took 165.801 / 171.105 ms and 991,236 shared hits (forced custom / generic).
- **Bounded frontier (`f15c42896`):** fixes that scan when the frontier proves a full page (0.289 / 0.263 ms, 449 hits, fallback child never executed). It bounds *additional* work, not the original selector. With a short proven prefix, the skewed, separated and media-filtered cases still took the expensive generic fallback. Keep it as a scratch experiment, not a fix.
- **Stock-like join/group SQL (`stock_shape`):** useful next experiment, not yet safe. It reduces several high-cost cases but chose an expensive generic scan for sparse rare and empty inputs. This arm is a synthetic SQL approximation of stock, not a measurement of the actual Rails request.

Median execution ms (three rotated `EXPLAIN ANALYZE` replays, custom / generic):

| Local synthetic case | Existing `TagPage` | Bounded frontier | Stock-like SQL |
| --- | ---: | ---: | ---: |
| Heavy interleaved | 0.805 / 437.823 | 0.289 / 0.263 | 0.130 / 0.105 |
| Heavy skewed | 1.005 / 295.309 | 1.307 / 278.879 | 0.395 / 0.598 |
| Heavy separated | 68.521 / 551.912 | 71.830 / 581.188 | 58.482 / 172.967 |
| Media-filtered | 63.592 / 163.595 | 64.253 / 173.411 | 1.522 / 1.568 |
| Sparse rare | 0.043 / 0.042 | 0.066 / 0.054 | 0.026 / 28.724 |
| Empty | 0.018 / 0.015 | 0.041 / 0.034 | 0.009 / 28.841 |

## Evidence and reopening gate

The exact local evidence is preserved, unmodified, in `~/scratch/mastodon-hashtag-frontier-local.E9EABYvJ/`: `final-replays.tsv` (312 rows, [copy here](evidence/hashtag-option-plans.tsv)), `final-replays.log` (compiled SQL and binds’ types plus reduced results), `explain/` (312 full JSON plans), `corpus.sql`, `experiment.rb`, `prior_lateral.rb`, and `README.md`. The matrix used PostgreSQL 18.7, Ruby 4.0.10, and pinned Qsql `531fbdaf1d32`; ordered IDs matched across all arms in both forced modes. The numbers are local synthetic selector execution, not quiet endpoint timings or observed auto-plan frequencies. For the historical retained-fixture problem, see [the earlier profile](../phase2/hashtag-followup/REPORT.md); that single replay also is not an admission gate.

Reopen only with a candidate that clears the exact 40-row ANY control, both cursor directions, rare/empty, heavy skew/separation, and media under custom, generic and warmed auto plans on matched data. Keep stock and the unchanged all/none recipe as controls. Require same-runtime quiet repeats with reversed arm order, body/`Link`/flight parity, and no material median or tail regression before changing the integration pin. No new patch or benchmark run was made for this decision.
