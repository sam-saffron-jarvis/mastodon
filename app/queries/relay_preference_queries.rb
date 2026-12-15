# frozen_string_literal: true

# Every remaining statement against relay_preferences. The RelayPreference
# ActiveRecord model is retired; this module is the only application-level SQL
# surface for the table.
module RelayPreferenceQueries
  extend Qsql::Queries

  fragment :columns, 'id, account_id, relay_id, enabled, created_at, updated_at'

  Find = one 'SELECT {columns} FROM relay_preferences WHERE id = :id LIMIT 1'

  FindByRelayAndAccount = one <<~SQL
    SELECT {columns} FROM relay_preferences
    WHERE relay_id = :relay_id AND account_id = :account_id
    LIMIT 1
  SQL

  ForAccount = many 'SELECT {columns} FROM relay_preferences WHERE account_id = :account_id ORDER BY id'
  EnabledRelayIds = column 'SELECT relay_id FROM relay_preferences WHERE account_id = :account_id AND enabled ORDER BY id'

  Insert = one <<~SQL
    INSERT INTO relay_preferences (account_id, relay_id, enabled, created_at, updated_at)
    VALUES (:account_id, :relay_id, :enabled, :now, :now)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE relay_preferences
    SET enabled = :enabled, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM relay_preferences WHERE id = :id'

  Upsert = one <<~SQL
    INSERT INTO relay_preferences (account_id, relay_id, enabled, created_at, updated_at)
    VALUES (:account_id, :relay_id, false, :now, :now)
    ON CONFLICT (account_id, relay_id)
    DO UPDATE SET enabled = EXCLUDED.enabled, updated_at = EXCLUDED.updated_at
    RETURNING {columns}
  SQL

  UpsertAll = exec <<~SQL
    INSERT INTO relay_preferences (account_id, relay_id, enabled, created_at, updated_at)
    SELECT :account_id, relay_id, true, :now, :now
    FROM UNNEST(:relay_ids::bigint[]) AS rows(relay_id)
    ON CONFLICT (account_id, relay_id)
    DO UPDATE SET enabled = EXCLUDED.enabled, updated_at = EXCLUDED.updated_at
  SQL
end
