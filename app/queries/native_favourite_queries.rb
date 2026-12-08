# frozen_string_literal: true

module NativeFavouriteQueries
  extend Qsql::Queries

  fragment :local_status, <<~SQL
    FROM statuses s
    JOIN accounts author ON author.id = s.account_id AND author.domain IS NULL
    JOIN accounts actor ON actor.id = :account_id AND actor.domain IS NULL
    WHERE s.id = :status_id AND s.deleted_at IS NULL AND s.local
      AND s.reblog_of_id IS NULL AND s.visibility IN (0, 1)
  SQL

  Exists = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM favourites WHERE account_id = :account_id AND status_id = :status_id)
  SQL

  UnfavouriteResponse = one <<~SQL
    SELECT (SELECT id FROM favourites WHERE account_id = :account_id AND status_id = s.id) AS favourite_id,
           (SELECT favourites_count FROM status_stats WHERE status_id = s.id) AS favourites_count
    {local_status}
  SQL

  # Serializes native mutations to the same status without blocking FK key-share locks.
  LockStatus = value <<~SQL
    SELECT s.account_id
    {local_status}
    FOR NO KEY UPDATE OF s
  SQL

  KeptReblog = value <<~SQL
    SELECT EXISTS (
      SELECT 1 FROM statuses WHERE account_id = :account_id AND reblog_of_id = :status_id AND deleted_at IS NULL
    )
  SQL

  LockFavourite = value <<~SQL
    SELECT id FROM favourites WHERE account_id = :account_id AND status_id = :status_id FOR UPDATE
  SQL

  LockCount = value <<~SQL
    SELECT favourites_count FROM status_stats
    WHERE status_id = :status_id AND untrusted_favourites_count IS NULL AND untrusted_reblogs_count IS NULL
    FOR NO KEY UPDATE
  SQL

  InsertFavourite = value <<~SQL
    INSERT INTO favourites (account_id, status_id, created_at, updated_at)
    VALUES (:account_id, :status_id, :now, :now)
    ON CONFLICT (account_id, status_id) DO NOTHING
    RETURNING id
  SQL

  DeleteFavourite = exec <<~SQL
    DELETE FROM favourites WHERE id = :id
  SQL

  UpdateCount = exec <<~SQL
    UPDATE status_stats SET favourites_count = :count, updated_at = :now WHERE status_id = :status_id
  SQL
end
