# frozen_string_literal: true

module BackupExportQueries
  extend Qsql::Queries

  StatusesByAccount = many <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.account_id = :account_id AND s.deleted_at IS NULL AND s.id > :after_id
    ORDER BY s.id ASC
    LIMIT :limit
  SQL


  AttachedMediaByAccount = many <<~SQL
    SELECT m.* FROM media_attachments m
    WHERE m.account_id = :account_id AND m.file_file_name IS NOT NULL AND m.id > :after_id
    ORDER BY m.id ASC
    LIMIT :limit
  SQL

  CountStatusesByAccount = value <<~SQL
    SELECT COUNT(*) FROM statuses s
    WHERE s.account_id = :account_id AND s.deleted_at IS NULL
  SQL

  FavouriteStatusesByAccount = many <<~SQL
    SELECT s.* FROM statuses s
    INNER JOIN favourites f ON f.status_id = s.id
    WHERE f.account_id = :account_id AND s.deleted_at IS NULL AND s.id > :after_id
    ORDER BY s.id ASC
    LIMIT :limit
  SQL

  BookmarkedStatusesByAccount = many <<~SQL
    SELECT s.* FROM statuses s
    INNER JOIN bookmarks b ON b.status_id = s.id
    WHERE b.account_id = :account_id AND s.deleted_at IS NULL AND s.id > :after_id
    ORDER BY s.id ASC
    LIMIT :limit
  SQL
end
