# frozen_string_literal: true

module BackupQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL.squish
    id, dump_content_type, dump_file_name, dump_file_size, dump_updated_at,
    processed, created_at, updated_at, user_id
  SQL

  Find = one 'SELECT {columns} FROM backups WHERE id = :id LIMIT 1'

  Count = value 'SELECT COUNT(*) FROM backups'

  SumDumpFileSize = value 'SELECT COALESCE(SUM(dump_file_size), 0) FROM backups'

  RecentForUser = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM backups WHERE user_id = :user_id AND created_at >= :since)
  SQL

  Rows = many <<~SQL
    SELECT {columns} FROM backups
    WHERE (:user_id::bigint IS NULL OR user_id = :user_id::bigint)
      AND (:id::bigint IS NULL OR id = :id::bigint)
      AND (:created_before::timestamp IS NULL OR created_at < :created_before::timestamp)
    ORDER BY id ASC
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

  DeleteWhere = exec <<~SQL
    DELETE FROM backups
    WHERE (:user_id::bigint IS NULL OR user_id = :user_id::bigint)
      AND (:id::bigint IS NULL OR id = :id::bigint)
      AND (:created_before::timestamp IS NULL OR created_at < :created_before::timestamp)
  SQL
end
