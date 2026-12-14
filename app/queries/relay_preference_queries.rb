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

  # `RelayPreference.where(...).includes(:relay).find_each` shapes. Optional
  # markers cover the stock combinations in Form::RelayPreferencesBatch and
  # Settings::RelayPreferencesController.
  Rows = many <<~SQL
    SELECT {columns} FROM relay_preferences
    WHERE TRUE
      /*account*/
      /*relay*/
      /*enabled*/
      /*relay_ids*/
      /*exclude_relay_ids*/
    ORDER BY id ASC
  SQL

  Rows.optional(:account, 'AND account_id = :account_id')
    .optional(:relay, 'AND relay_id = :relay_id')
    .optional(:enabled, 'AND enabled = :enabled')
    .optional(:relay_ids, 'AND relay_id = ANY(:relay_ids::bigint[])')
    .optional(:exclude_relay_ids, 'AND relay_id <> ALL(:exclude_relay_ids::bigint[])')

  Count = value 'SELECT COUNT(*) FROM relay_preferences'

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
    VALUES (:account_id, :relay_id, :enabled, :now, :now)
    ON CONFLICT (account_id, relay_id)
    DO UPDATE SET enabled = EXCLUDED.enabled, updated_at = EXCLUDED.updated_at
    RETURNING {columns}
  SQL

  UpsertAll = exec <<~SQL
    INSERT INTO relay_preferences (account_id, relay_id, enabled, created_at, updated_at)
    SELECT account_id, relay_id, enabled, :now, :now
    FROM UNNEST(:account_ids::bigint[], :relay_ids::bigint[], :enableds::boolean[])
      AS rows(account_id, relay_id, enabled)
    ON CONFLICT (account_id, relay_id)
    DO UPDATE SET enabled = EXCLUDED.enabled, updated_at = EXCLUDED.updated_at
  SQL
end
