# frozen_string_literal: true

module SiteUploadQueries
  extend Qsql::Queries

  COLUMNS = 'id, blurhash, file_content_type, file_file_name, file_file_size, file_updated_at, meta, var, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM site_uploads WHERE id = :id LIMIT 1"
  FindByVar = one "SELECT #{COLUMNS} FROM site_uploads WHERE var = :var ORDER BY id ASC LIMIT 1"
  ByVar = many "SELECT #{COLUMNS} FROM site_uploads WHERE var = :var ORDER BY id ASC"
  ByIds = many "SELECT #{COLUMNS} FROM site_uploads WHERE id = ANY(:ids::bigint[]) ORDER BY id ASC"
  Count = value 'SELECT COUNT(*) FROM site_uploads'
  SumFileFileSize = value 'SELECT COALESCE(SUM(file_file_size), 0) FROM site_uploads'

  ExistsByVar = value 'SELECT 1 AS one FROM site_uploads WHERE var = :var LIMIT 1'
  ExistsByVarExcept = value 'SELECT 1 AS one FROM site_uploads WHERE var = :var AND id <> :except_id LIMIT 1'

  Insert = one <<~SQL
    INSERT INTO site_uploads (blurhash, file_content_type, file_file_name, file_file_size, file_updated_at, meta, var, created_at, updated_at)
    VALUES (:blurhash, :file_content_type, :file_file_name, :file_file_size, :file_updated_at, CAST(:meta AS json), :var, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE site_uploads SET blurhash = :blurhash, file_content_type = :file_content_type, file_file_name = :file_file_name,
      file_file_size = :file_file_size, file_updated_at = :file_updated_at, meta = CAST(:meta AS json), var = :var, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM site_uploads WHERE id = :id'
end
