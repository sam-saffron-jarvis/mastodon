# frozen_string_literal: true

module SoftwareUpdateQueries
  extend Qsql::Queries

  COLUMNS = 'id, end_of_support, release_notes, type, urgent, version, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM software_updates WHERE id = :id LIMIT 1"
  All = many "SELECT #{COLUMNS} FROM software_updates ORDER BY id ASC"
  Urgent = many "SELECT #{COLUMNS} FROM software_updates WHERE urgent = TRUE ORDER BY id ASC"
  KnownVersions = column 'SELECT version FROM software_updates WHERE version = ANY(:versions::text[])'
  ByVersions = many "SELECT #{COLUMNS} FROM software_updates WHERE version = ANY(:versions::text[]) ORDER BY id ASC"
  Count = value 'SELECT COUNT(*) FROM software_updates'

  Insert = one <<~SQL
    INSERT INTO software_updates (end_of_support, release_notes, type, urgent, version, created_at, updated_at)
    VALUES (:end_of_support, :release_notes, :type, :urgent, :version, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Upsert = one <<~SQL
    INSERT INTO software_updates (end_of_support, release_notes, type, urgent, version, created_at, updated_at)
    VALUES (:end_of_support, :release_notes, :type, :urgent, :version, :created_at, :updated_at)
    ON CONFLICT (version) DO UPDATE SET
      end_of_support = EXCLUDED.end_of_support,
      release_notes = EXCLUDED.release_notes,
      type = EXCLUDED.type,
      urgent = EXCLUDED.urgent,
      updated_at = EXCLUDED.updated_at
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM software_updates WHERE id = :id'
  DeleteByVersionsNot = exec 'DELETE FROM software_updates WHERE version <> ALL(:versions::text[])'
end

module SoftwareDeprecationQueries
  extend Qsql::Queries

  COLUMNS = 'id, branch, end_of_support, warning_issued, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM software_deprecations WHERE id = :id LIMIT 1"
  FindByBranch = one "SELECT #{COLUMNS} FROM software_deprecations WHERE branch = :branch ORDER BY id ASC LIMIT 1"
  All = many "SELECT #{COLUMNS} FROM software_deprecations ORDER BY id ASC"

  Insert = one <<~SQL
    INSERT INTO software_deprecations (branch, end_of_support, warning_issued, created_at, updated_at)
    VALUES (:branch, :end_of_support, :warning_issued, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  UpdateAll = one <<~SQL
    UPDATE software_deprecations
    SET branch = :branch, end_of_support = :end_of_support, warning_issued = :warning_issued, updated_at = :updated_at
    WHERE id = :id
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM software_deprecations WHERE id = :id'
  DeleteByBranchNot = exec 'DELETE FROM software_deprecations WHERE branch <> :branch'
end
