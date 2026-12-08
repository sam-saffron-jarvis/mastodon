# Independent review receipts

These were actual `claude-opus-5-5`, selected through the allowed `claude-bin:opus` alias. The live subscription check was below the 95% cutoff (72% week at dispatch). Each reviewer independently inspected code; the parent owned C2 runtime checks and publication.

| Work | Reviewed pin | Result |
|---|---|---|
| Fresh favourite and intermediate ordered list pipeline | `5e1f96a5`, `1c48ad3b` | Approved; actual wire baseline 31→32 and 10→11; checked PostgreSQL order at Bind, callback position, no retry after effects. |
| Final single-transaction list delete | `2c8d32d39` / integrated `c78c8dbb6` | Approved. Verified owned lookup, explicit READ COMMITTED, competing FK lock, stock dependent callbacks/order, error handling and terminal rollback. Parent lock remains held through populated-list cleanup; no contention benchmark establishes a universal win. |
| Verify credentials | `da747d45` | Approved; sparse viewer gets no extra-batch flight savings and must not be reported as a win for this change. |
| Unsigned outbox | `4c6ff28e` | Approved. Reviewed page order, cursor direction, nil URI, reply origin/visibility/order, shared serializer and signed fallback. Heavy-owner planner behavior not proven by the four-item matched fixture. |
| Maxpipe wrappers | `509743b6` | Approved. Verified input stability and cached fields, same dependency graph, same fallback. Local fixture measured 3.5% lower allocations but remained slightly behind ordinary native at socket. |
| Invalid policy enum | `c22bd7a62` | Approved. Rails' own `EnumType#assert_valid_value` makes the routing decision; form numeric strings remain invalid while permitted JSON numbers stay native. Same stock error and no post-effect fallback. |
| First ANY lateral attempt | `64a3007e` | Correct results, but independent review found an open worst-case: a hot visible tag plus a large mostly ineligible tag would force scanning the latter's whole history despite enough visible rows in the first. It must not be published simply because the headline case gets faster. |

Review was source-based, not an independent runtime reproduction of every historical row. Local request tests and C2 traces provide separate runtime coverage. Full runtime tests for arbitrary concurrency, production cache state, and historical cold browser tails were not claimed.
