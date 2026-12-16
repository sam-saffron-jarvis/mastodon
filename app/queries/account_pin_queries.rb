# frozen_string_literal: true

module AccountPinQueries
  extend Qsql::Queries

  COLUMNS = 'id, account_id, target_account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_pins WHERE id = :id LIMIT 1"
  FindPair = one "SELECT #{COLUMNS} FROM account_pins WHERE account_id = :account_id AND target_account_id = :target_account_id"
  EndorsedTargetIds = column <<~SQL
    SELECT target_account_id FROM account_pins
    WHERE account_id = :account_id AND target_account_id = ANY(:target_account_ids::bigint[])
  SQL

  fragment :visible_endorsements, <<~SQL
    SELECT to_jsonb(a) - 'private_key' AS account_attributes, to_jsonb(s) AS stat_attributes,
           CASE WHEN u.id IS NOT NULL THEN
             jsonb_build_object('id', u.id, 'account_id', u.account_id, 'role_id', u.role_id, 'settings', u.settings)
           END AS user_attributes
    FROM account_pins p
    JOIN accounts a ON a.id = p.target_account_id
    LEFT JOIN account_stats s ON s.account_id = a.id
    LEFT JOIN users u ON u.account_id = a.id
    WHERE p.account_id = :account_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
  SQL

  VisibleEndorsements = many '{visible_endorsements} ORDER BY p.id DESC'
  VisibleEndorsementPage = many(<<~SQL)
    {visible_endorsements} /*before*/ /*after*/
    ORDER BY p.target_account_id DESC LIMIT :limit
  SQL
  VisibleEndorsementPage.optional(:before, 'AND p.target_account_id < :max_id')
    .optional(:after, 'AND p.target_account_id > :since_id')

  OutgoingIds = column 'SELECT id FROM account_pins WHERE account_id = :account_id ORDER BY id'
  IncomingIds = column 'SELECT id FROM account_pins WHERE target_account_id = :account_id ORDER BY id'

  ReassignOwner = exec <<~SQL
    UPDATE account_pins SET account_id = :new_account_id, updated_at = :now
    WHERE id = :id AND account_id = :old_account_id
  SQL
  ReassignTarget = exec <<~SQL
    UPDATE account_pins SET target_account_id = :new_account_id, updated_at = :now
    WHERE id = :id AND target_account_id = :old_account_id
  SQL

  # The follow must survive until this insert commits. A waiting unfollow
  # will then see and remove the pin in its next statement.
  Insert = one <<~SQL
    INSERT INTO account_pins (account_id, target_account_id, created_at, updated_at)
    SELECT account_id, target_account_id, :created_at, :updated_at FROM follows
    WHERE account_id = :account_id AND target_account_id = :target_account_id
    FOR SHARE
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM account_pins WHERE id = :id'
  DeletePair = exec 'DELETE FROM account_pins WHERE account_id = :account_id AND target_account_id = :target_account_id'
end
