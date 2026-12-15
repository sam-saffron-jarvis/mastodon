# frozen_string_literal: true

module StatusPins::Queries
  extend Qsql::Queries

  CountForAccount = value 'SELECT COUNT(*) FROM status_pins WHERE account_id = :account_id'
  DeleteForAccount = exec 'DELETE FROM status_pins WHERE account_id = :account_id'
  Transfer = exec <<~SQL
    UPDATE status_pins p SET account_id = :into, updated_at = :now
    WHERE p.account_id = :from_id AND NOT EXISTS (
      SELECT 1 FROM status_pins kept WHERE kept.account_id = :into AND kept.status_id = p.status_id
    )
  SQL
  CountStatusPins = value 'SELECT COUNT(*) FROM status_pins'
  PinnedStatusIds = many(<<~SQL).skip_if_empty(:ids)
    SELECT p.status_id FROM status_pins p
    WHERE p.account_id = :account_id AND p.status_id = ANY(:ids::bigint[])
  SQL
  StatusPinPair = one 'SELECT * FROM status_pins WHERE account_id = :account_id AND status_id = :status_id LIMIT 1'
  StatusPinByStatus = one 'SELECT * FROM status_pins WHERE status_id = :status_id LIMIT 1'
  StatusPinIdsByAccount = column 'SELECT status_id FROM status_pins WHERE account_id = :account_id ORDER BY id'
  PinnedStatusesForAccount = many <<~SQL
    SELECT s.* FROM status_pins p JOIN statuses s ON s.id = p.status_id
    WHERE p.account_id = :account_id AND s.deleted_at IS NULL
    ORDER BY p.created_at DESC, p.id DESC
  SQL
  FindStatusPin = one 'SELECT * FROM status_pins WHERE id = :id'
  InsertStatusPin = one <<~SQL
    INSERT INTO status_pins (account_id, status_id, created_at, updated_at)
    VALUES (:account_id, :status_id, :created_at, :updated_at) RETURNING *
  SQL
  LockPinOwner = one 'SELECT id FROM accounts WHERE id = :id FOR NO KEY UPDATE'
  UpdateStatusPin = one <<~SQL
    UPDATE status_pins SET account_id = :account_id, status_id = :status_id, updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  DeleteStatusPin = exec 'DELETE FROM status_pins WHERE id = :id'
end
