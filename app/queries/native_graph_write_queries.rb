# frozen_string_literal: true

module NativeGraphWriteQueries
  extend Qsql::Queries

  InsertFollow = value <<~SQL.squish
    INSERT INTO follows (account_id, target_account_id, show_reblogs, notify, languages, uri, created_at, updated_at)
    VALUES (:account_id, :target_account_id, :show_reblogs, :notify, :languages, :uri, :created_at, :updated_at)
    RETURNING id
  SQL

  IncrementFollowingCount = one <<~SQL
    INSERT INTO account_stats (account_id, following_count, created_at, updated_at)
    VALUES (:account_id, 1, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT (account_id) DO UPDATE
    SET following_count = account_stats.following_count + 1, updated_at = CURRENT_TIMESTAMP
    RETURNING id, account_id, followers_count, following_count, statuses_count, last_status_at, created_at, updated_at
  SQL

  IncrementFollowersCount = one <<~SQL
    INSERT INTO account_stats (account_id, followers_count, created_at, updated_at)
    VALUES (:account_id, 1, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT (account_id) DO UPDATE
    SET followers_count = account_stats.followers_count + 1, updated_at = CURRENT_TIMESTAMP
    RETURNING id, account_id, followers_count, following_count, statuses_count, last_status_at, created_at, updated_at
  SQL

  UpdateFollowOptions = value <<~SQL.squish
    UPDATE follows SET updated_at = :now /*show_reblogs*/ /*notify*/ /*languages*/
    WHERE id = :id AND account_id = :account_id AND target_account_id = :target_account_id RETURNING id
  SQL
  UpdateFollowOptions.optional(:show_reblogs, ', show_reblogs = :show_reblogs')
    .optional(:notify, ', notify = :notify')
    .optional(:languages, ', languages = :languages')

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
