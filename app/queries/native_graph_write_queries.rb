# frozen_string_literal: true

module NativeGraphWriteQueries
  extend Qsql::Queries

  InsertNote = value <<~SQL
    INSERT INTO account_notes (account_id, target_account_id, comment, created_at, updated_at)
    VALUES (:account_id, :target_account_id, :comment, :now, :now)
    ON CONFLICT (account_id, target_account_id) DO NOTHING
    RETURNING id
  SQL

  UpdateNote = value <<~SQL
    UPDATE account_notes
    SET comment = :comment, updated_at = :now
    WHERE id = :id
    RETURNING id
  SQL

  DeleteNote = value <<~SQL
    DELETE FROM account_notes
    WHERE account_id = :account_id AND target_account_id = :target_account_id
    RETURNING id
  SQL

  InsertDomainBlock = value <<~SQL
    INSERT INTO account_domain_blocks (account_id, domain, created_at, updated_at)
    VALUES (:account_id, :domain, :now, :now)
    ON CONFLICT (account_id, domain) DO NOTHING
    RETURNING id
  SQL

  DeleteDomainBlock = value <<~SQL
    DELETE FROM account_domain_blocks
    WHERE account_id = :account_id AND domain = :domain
    RETURNING id
  SQL

  InsertPin = value <<~SQL
    INSERT INTO account_pins (account_id, target_account_id, created_at, updated_at)
    VALUES (:account_id, :target_account_id, :now, :now)
    ON CONFLICT (account_id, target_account_id) DO NOTHING
    RETURNING id
  SQL

  DeletePin = value <<~SQL
    DELETE FROM account_pins
    WHERE account_id = :account_id AND target_account_id = :target_account_id
    RETURNING id
  SQL
end
