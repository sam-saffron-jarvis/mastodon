# frozen_string_literal: true

# Every remaining statement against relays. The Relay ActiveRecord model is
# retired; this module is the only application-level SQL surface for the table.
module RelayQueries
  extend Qsql::Queries

  fragment :columns, 'id, account_id, direction, state, inbox_url, requires_opt_in, uri, follow_activity_id, created_at, updated_at'

  Find = one 'SELECT {columns} FROM relays WHERE id = :id LIMIT 1'

  FindByAccount = one 'SELECT {columns} FROM relays WHERE account_id = :account_id LIMIT 1'

  FindByFollowActivityId = one 'SELECT {columns} FROM relays WHERE follow_activity_id = :follow_activity_id LIMIT 1'

  ExistsByUri = value 'SELECT 1 AS present FROM relays WHERE uri = :uri LIMIT 1'

  Count = value 'SELECT count(*) FROM relays'
  AdminList = many 'SELECT {columns} FROM relays ORDER BY id'
  OptInOptions = many 'SELECT {columns} FROM relays WHERE state = 2 AND requires_opt_in ORDER BY id'
  HasOptInOptions = value 'SELECT EXISTS (SELECT 1 FROM relays WHERE state = 2 AND requires_opt_in)'

  ForwardingActor = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM relays WHERE account_id = :account_id AND state = 2 AND direction = 0)
  SQL

  DeliveryInboxes = column <<~SQL
    SELECT inbox_url FROM relays
    WHERE state = 2 AND (
      NOT requires_opt_in OR EXISTS (
        SELECT 1 FROM relay_preferences
        WHERE relay_preferences.relay_id = relays.id
          AND relay_preferences.account_id = :account_id
          AND relay_preferences.enabled
      )
    )
    ORDER BY id
  SQL

  Insert = one <<~SQL
    INSERT INTO relays (account_id, direction, state, inbox_url, requires_opt_in, uri, follow_activity_id, created_at, updated_at)
    VALUES (:account_id, :direction, :state, :inbox_url, :requires_opt_in, :uri, :follow_activity_id, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE relays
    SET account_id = :account_id, direction = :direction, state = :state, inbox_url = :inbox_url,
        requires_opt_in = :requires_opt_in, uri = :uri, follow_activity_id = :follow_activity_id,
        updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM relays WHERE id = :id'

  DeletePreferences = exec 'DELETE FROM relay_preferences WHERE relay_id = :relay_id'
end
