# frozen_string_literal: true

module BackupQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL.squish
    id, dump_content_type, dump_file_name, dump_file_size, dump_updated_at,
    processed, created_at, updated_at, user_id
  SQL

  Find = one 'SELECT {columns} FROM backups WHERE id = :id LIMIT 1'

  CountForUser = value 'SELECT COUNT(*) FROM backups WHERE user_id = :user_id'
  LatestForUser = one 'SELECT {columns} FROM backups WHERE user_id = :user_id ORDER BY id DESC LIMIT 1'

  SumDumpFileSize = value 'SELECT COALESCE(SUM(dump_file_size), 0) FROM backups'

  RecentForUser = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM backups WHERE user_id = :user_id AND created_at >= :since)
  SQL

  FindOwned = one 'SELECT {columns} FROM backups WHERE user_id = :user_id AND id = :id LIMIT 1'
  ListForUser = many 'SELECT {columns} FROM backups WHERE user_id = :user_id ORDER BY id'

  OtherBackupsBatch = many <<~SQL
    SELECT {columns} FROM backups
    WHERE user_id = :user_id AND id <> :keep_id AND (:after_id::bigint IS NULL OR id > :after_id)
    ORDER BY id LIMIT :limit
  SQL

  ExpiredBatch = many <<~SQL
    SELECT {columns} FROM backups
    WHERE created_at < :before AND (:after_id::bigint IS NULL OR id > :after_id)
    ORDER BY id LIMIT :limit
  SQL

  Insert = one <<~SQL
    INSERT INTO backups
      (dump_content_type, dump_file_name, dump_file_size, dump_updated_at,
       processed, created_at, updated_at, user_id)
    VALUES
      (:dump_content_type, :dump_file_name, :dump_file_size, :dump_updated_at,
       :processed, :created_at, :updated_at, :user_id)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE backups
    SET dump_content_type = :dump_content_type, dump_file_name = :dump_file_name,
        dump_file_size = :dump_file_size, dump_updated_at = :dump_updated_at,
        processed = :processed, updated_at = :updated_at, user_id = :user_id
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM backups WHERE id = :id'

end
