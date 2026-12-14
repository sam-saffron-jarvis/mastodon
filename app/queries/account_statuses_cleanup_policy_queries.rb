# frozen_string_literal: true

module AccountStatusesCleanupPolicyQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(p) AS attributes FROM account_statuses_cleanup_policies p WHERE p.id = :id LIMIT 1'
  FindByAccountId = one 'SELECT to_jsonb(p) AS attributes FROM account_statuses_cleanup_policies p WHERE p.account_id = :account_id LIMIT 1'
  Collection = many <<~SQL.squish
    SELECT to_jsonb(p) AS attributes FROM account_statuses_cleanup_policies p
    WHERE TRUE /*id*/ /*id_null*/ /*account_id*/ /*account_id_null*/ /*enabled*/
      /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND p.id = :id')
    .optional(:id_null, 'AND FALSE')
    .optional(:account_id, 'AND p.account_id = :account_id')
    .optional(:account_id_null, 'AND p.account_id IS NULL')
    .optional(:enabled, 'AND p.enabled = TRUE')
    .optional(:by_id_asc, order: 'ORDER BY p.id ASC')
    .optional(:by_id_desc, order: 'ORDER BY p.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Count = value 'SELECT count(*) FROM account_statuses_cleanup_policies p'
  StatusesToDelete = many <<~SQL.squish
    SELECT to_jsonb(s) AS attributes FROM statuses s
    WHERE s.account_id = :account_id AND s.deleted_at IS NULL
      AND s.id >= :min_id AND s.id <= :max_id
      /*exclude_direct*/ /*exclude_pinned*/ /*exclude_polls*/ /*exclude_media*/
      /*exclude_self_fav*/ /*exclude_self_bookmark*/ /*min_reblogs*/ /*min_favs*/
    ORDER BY s.id ASC LIMIT :limit
  SQL
  StatusesToDelete.optional(:exclude_direct, 'AND s.visibility <> 3')
    .optional(:exclude_pinned, 'AND NOT EXISTS (SELECT 1 FROM status_pins sp WHERE sp.account_id = :account_id AND sp.status_id = s.id)')
    .optional(:exclude_polls, 'AND NOT EXISTS (SELECT 1 FROM polls p WHERE p.status_id = s.id)')
    .optional(:exclude_media, 'AND NOT EXISTS (SELECT 1 FROM media_attachments ma WHERE ma.status_id = s.id)')
    .optional(:exclude_self_fav, 'AND NOT EXISTS (SELECT 1 FROM favourites f WHERE f.account_id = :account_id AND f.status_id = s.id)')
    .optional(:exclude_self_bookmark, 'AND NOT EXISTS (SELECT 1 FROM bookmarks b WHERE b.account_id = :account_id AND b.status_id = s.id)')
    .optional(:min_reblogs, 'AND COALESCE((SELECT ss.reblogs_count FROM status_stats ss WHERE ss.status_id = s.id), 0) < :min_reblogs')
    .optional(:min_favs, 'AND COALESCE((SELECT ss.favourites_count FROM status_stats ss WHERE ss.status_id = s.id), 0) < :min_favs')
  ComputeCutoffId = value <<~SQL.squish
    SELECT MAX(id) AS max_id FROM (
      SELECT s.id FROM statuses s
      WHERE s.account_id = :account_id AND s.deleted_at IS NULL
        AND s.id >= :min_id AND s.id <= :max_id
      ORDER BY s.id ASC LIMIT :limit
    ) t
  SQL
  Insert = one <<~SQL.squish
    INSERT INTO account_statuses_cleanup_policies (account_id, enabled, keep_direct, keep_media, keep_pinned, keep_polls,
      keep_self_bookmark, keep_self_fav, min_favs, min_reblogs, min_status_age, created_at, updated_at)
    VALUES (:account_id, :enabled, :keep_direct, :keep_media, :keep_pinned, :keep_polls,
      :keep_self_bookmark, :keep_self_fav, :min_favs, :min_reblogs, :min_status_age, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL.squish
    INSERT INTO account_statuses_cleanup_policies (id, account_id, enabled, keep_direct, keep_media, keep_pinned, keep_polls,
      keep_self_bookmark, keep_self_fav, min_favs, min_reblogs, min_status_age, created_at, updated_at)
    VALUES (:id, :account_id, :enabled, :keep_direct, :keep_media, :keep_pinned, :keep_polls,
      :keep_self_bookmark, :keep_self_fav, :min_favs, :min_reblogs, :min_status_age, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL.squish
    UPDATE account_statuses_cleanup_policies SET
      account_id = :account_id, enabled = :enabled, keep_direct = :keep_direct, keep_media = :keep_media,
      keep_pinned = :keep_pinned, keep_polls = :keep_polls, keep_self_bookmark = :keep_self_bookmark,
      keep_self_fav = :keep_self_fav, min_favs = :min_favs, min_reblogs = :min_reblogs,
      min_status_age = :min_status_age, updated_at = :updated_at
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM account_statuses_cleanup_policies WHERE id = :id'
  DeleteByIds = exec 'DELETE FROM account_statuses_cleanup_policies WHERE id = ANY(:ids::bigint[])'
  DeleteByAccountId = exec 'DELETE FROM account_statuses_cleanup_policies WHERE account_id = :account_id'
end
