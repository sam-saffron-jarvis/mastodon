# frozen_string_literal: true

module AccountMigrationQueries
  extend Qsql::Queries

  COLUMNS = 'id, acct, followers_count, account_id, target_account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_migrations WHERE id = :id LIMIT 1"
  LatestForAccount = one "SELECT #{COLUMNS} FROM account_migrations WHERE account_id = :account_id ORDER BY id DESC LIMIT 1"

  HistoryForAccount = many <<~SQL
    SELECT m.*, to_jsonb(destination) - 'private_key' AS target_attributes
    FROM account_migrations m
    LEFT JOIN accounts destination ON destination.id = m.target_account_id
    WHERE m.account_id = :account_id
    ORDER BY m.id DESC
  SQL

  CooldownForAccount = one <<~SQL
    SELECT #{COLUMNS} FROM account_migrations
    WHERE account_id = :account_id AND created_at >= :created_after
    ORDER BY id ASC LIMIT 1
  SQL

  DeliveryRecord = one <<~SQL
    SELECT m.*, to_jsonb(origin) - 'private_key' AS source_attributes,
                to_jsonb(destination) - 'private_key' AS target_attributes
    FROM account_migrations m
    JOIN accounts origin ON origin.id = m.account_id
    JOIN accounts destination ON destination.id = m.target_account_id
    WHERE m.id = :id
  SQL

  Insert = one <<~SQL
    INSERT INTO account_migrations (acct, followers_count, account_id, target_account_id, created_at, updated_at)
    VALUES (:acct, :followers_count, :account_id, :target_account_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE account_migrations SET acct = :acct, followers_count = :followers_count, account_id = :account_id,
      target_account_id = :target_account_id, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM account_migrations WHERE id = :id'
  DeleteByAccountId = exec 'DELETE FROM account_migrations WHERE account_id = :account_id'
end
