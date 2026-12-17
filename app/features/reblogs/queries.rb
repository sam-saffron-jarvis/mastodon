# frozen_string_literal: true

module Reblogs
  module Queries
    extend Qsql::Queries

    OwnedKept = one <<~SQL
      SELECT s.* FROM statuses s
      WHERE s.account_id = :account_id AND s.reblog_of_id = :reblog_of_id AND s.deleted_at IS NULL
      ORDER BY s.id DESC LIMIT 1
    SQL

    OriginalIdForKeptBoost = value <<~SQL
      SELECT reblog_of_id FROM statuses
      WHERE id = :id AND deleted_at IS NULL AND reblog_of_id IS NOT NULL
    SQL

    ReblogExists = value <<~SQL
      SELECT EXISTS (
        SELECT 1 FROM statuses s
        WHERE s.account_id = :account_id AND s.reblog_of_id = :reblog_of_id
          AND s.id <> :exclude_id AND s.deleted_at IS NULL
      )
    SQL

    fragment :kept_boosts, <<~SQL
      WHERE s.reblog_of_id = :status_id AND s.deleted_at IS NULL
    SQL
    KeptBoosts = many 'SELECT s.* FROM statuses s {kept_boosts}'
    LocalBoostAuthorIds = column <<~SQL
      SELECT s.account_id FROM statuses s JOIN accounts a ON a.id = s.account_id
      {kept_boosts} AND a.domain IS NULL ORDER BY s.id
    SQL
    RemoteBoostAuthorInboxes = many <<~SQL
      SELECT a.shared_inbox_url, a.inbox_url FROM statuses s JOIN accounts a ON a.id = s.account_id
      {kept_boosts} AND a.domain IS NOT NULL AND a.protocol = 1
    SQL

    fragment :removal_scope, <<~SQL
      FROM statuses s
      WHERE s.reblog_of_id = :id AND (s.deleted_at IS NULL OR s.deleted_at = :deleted_at)
    SQL
    BoostsForRemoval = many 'SELECT s.* {removal_scope}'
    BoostAuthorsForRemoval = column 'SELECT s.account_id {removal_scope}'

    # A foreign key only protects against a physically missing original. A
    # concurrent soft deletion must not leave a new boost of a discarded post.
    LockKeptTarget = one 'SELECT id FROM statuses WHERE id = :id AND deleted_at IS NULL FOR SHARE'
  end
end
