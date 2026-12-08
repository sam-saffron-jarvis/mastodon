# Bounded list and followed hashtag write candidates

The probes below use the normal Rails routes, authentication, permissions and response
serializers. Native dispatch needs **both** `QSQL_WRITE_EXPERIMENT=1` and
`X-Qsql-Write: 1`. Observe `native.write_spike` (`endpoint`, `path`, `reason`)
and `sql.qsql`; a successful response alone cannot prove the native write ran.
Run write comparisons only against a disposable local test database and Redis.

| Method and Rails action | Telemetry endpoint | Candidate SQL scope | Stock behavior to check |
|---|---|---|---|
| `POST /api/v1/lists` (`create`) | `list_create` | Insert one list for the current account after model validation | Strong params/types, title and enum validation, account list cap, serializer |
| `PUT/PATCH /api/v1/lists/:id` (`update`) | `list_update` | Update changed fields only on the owned list | Omitted fields, unchanged timestamps on no-op, invalid values, hidden foreign lists |
| `DELETE /api/v1/lists/:id` (`destroy`) | `list_delete` | Delete an owned empty list after locking it and checking for members | List feed and reblog-key cleanup; lists with members use Rails dependent destroys |
| `POST /api/v1/lists/:list_id/accounts` (`create`) | `list_account_add` | Insert one membership for an active follow from the list owner | Model validation (including uniqueness/relationship), one stock `MergeWorker` job after insertion |
| `DELETE /api/v1/lists/:list_id/accounts` (`destroy`) | `list_account_remove` | Delete one active membership from the owned list | Stock `UnmergeWorker` job before deletion, leave unrelated memberships untouched |
| `POST /api/v1/tags/:id/follow` (`follow`) | `tag_follow_create` | Insert one `(account_id, tag_id)` follow of an existing normalized tag | Rails rate-limit count/headers, idempotence, account isolation, stock tag serializer |
| `POST /api/v1/tags/:id/unfollow` (`unfollow`) | `tag_follow_delete` | Delete at most one `(account_id, tag_id)` follow of an existing normalized tag | Stock `TagUnmergeWorker` even when already unfollowed, leave other accounts untouched |

The normal Rails path handles invalid/ambiguous inputs, no-op list updates, list
membership batches, self or pending memberships, missing memberships, and new tag
creation (including tag normalization, autosave and search indexing). Duplicate
tag follows stay stock. Common guard rejections such as read-only connections and
outer transactions also stay stock. Never repeat an ambiguous or failed native write
through Rails after a mutation or external effect might have occurred.

The pinned qsql Rails bridge only translates `PG::ReadOnlySqlTransaction`; it
does not provide Active Record's full constraint-error mapping or model lifecycle.
The experiments retain Rails model validation and explicitly call the same Rails
worker, feed and rate-limit APIs at the stock effect boundaries. Rails transactions
own rollback and commit, including rate-limit rollback compensation; qsql uses the
same PostgreSQL session. Expected uniqueness conflicts return no row before any
application effects and may take the stock path. Unexpected errors (including a
concurrent foreign key violation or a dropped connection) propagate without replay.
Neither qsql nor Rails can atomically commit PostgreSQL and Redis/Sidekiq effects.
Compare complete effects, not just response JSON or SQL round trips, before
considering any wider scope.
