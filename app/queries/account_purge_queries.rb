# frozen_string_literal: true

# Deleting an account must not materialize an entire timeline or follower list.
# Each write affects one account and one bounded batch, without holding a
# transaction open across model callbacks, indexing or publication.
module AccountPurgeQueries
  extend Qsql::Queries

  PreserveReported = exec <<~SQL
    UPDATE statuses SET deleted_at = NOW()
    WHERE account_id = :account_id AND deleted_at IS NULL AND id = ANY(:ids::bigint[])
  SQL

  Statuses = many <<~SQL
    SELECT * FROM statuses WHERE account_id = :account_id AND deleted_at IS NULL
      AND id <> ALL(:retained::bigint[]) /*after*/ ORDER BY id LIMIT :limit
  SQL
  Statuses.optional(:after, 'AND id > :after_id')

  DecrementFavourites = exec <<~SQL
    UPDATE status_stats SET favourites_count = GREATEST(0, favourites_count - 1)
    WHERE status_id = ANY(:ids::bigint[])
  SQL

  DeleteMentions = exec <<~SQL
    DELETE FROM mentions WHERE id IN (
      SELECT id FROM mentions WHERE account_id = :account_id
        AND status_id <> ALL(:retained::bigint[])
      ORDER BY id LIMIT :limit
    ) AND account_id = :account_id
  SQL

  DeletePolls = exec <<~SQL
    DELETE FROM polls WHERE id IN (
      SELECT id FROM polls WHERE account_id = :account_id
        AND status_id <> ALL(:retained::bigint[])
      ORDER BY id LIMIT :limit
    ) AND account_id = :account_id
  SQL

  DeleteSentNotifications = exec <<~SQL
    DELETE FROM notifications WHERE id IN (
      SELECT id FROM notifications WHERE from_account_id = :account_id
      ORDER BY id LIMIT :limit
    ) AND from_account_id = :account_id
  SQL

  DeleteSentRequests = exec <<~SQL
    DELETE FROM notification_requests WHERE id IN (
      SELECT id FROM notification_requests WHERE from_account_id = :account_id
      ORDER BY id LIMIT :limit
    ) AND from_account_id = :account_id
  SQL

  DeleteAccountNotes = exec <<~SQL
    DELETE FROM account_notes WHERE id IN (
      SELECT id FROM account_notes WHERE account_id = :account_id
      ORDER BY id LIMIT :limit
    ) AND account_id = :account_id
  SQL

  DeleteAccountPins = exec <<~SQL
    DELETE FROM account_pins WHERE id IN (
      SELECT id FROM account_pins WHERE account_id = :account_id
      ORDER BY id LIMIT :limit
    ) AND account_id = :account_id
  SQL

  DeleteConversations = exec <<~SQL
    DELETE FROM account_conversations WHERE id IN (
      SELECT id FROM account_conversations WHERE account_id = :account_id
      ORDER BY id LIMIT :limit
    ) AND account_id = :account_id
  SQL

  DeleteDomainBlocks = exec <<~SQL
    DELETE FROM account_domain_blocks WHERE id IN (
      SELECT id FROM account_domain_blocks WHERE account_id = :account_id
      ORDER BY id LIMIT :limit
    ) AND account_id = :account_id
  SQL

  DeleteMigrations = exec <<~SQL
    DELETE FROM account_migrations WHERE id IN (
      SELECT id FROM account_migrations WHERE account_id = :account_id
      ORDER BY id LIMIT :limit
    ) AND account_id = :account_id
  SQL

  DeleteNotifications = exec <<~SQL
    DELETE FROM notifications WHERE id IN (
      SELECT id FROM notifications WHERE account_id = :account_id
      ORDER BY id LIMIT :limit
    ) AND account_id = :account_id
  SQL

  DeleteStatusPins = exec <<~SQL
    DELETE FROM status_pins WHERE id IN (
      SELECT id FROM status_pins WHERE account_id = :account_id
      ORDER BY id LIMIT :limit
    ) AND account_id = :account_id
  SQL

  DeleteGeneratedAnnualReports = exec <<~SQL
    DELETE FROM generated_annual_reports WHERE id IN (
      SELECT id FROM generated_annual_reports WHERE account_id = :account_id
      ORDER BY id LIMIT :limit
    ) AND account_id = :account_id
  SQL

  OutgoingFollows = many <<~SQL
    SELECT * FROM follows WHERE account_id = :account_id /*after*/ ORDER BY id LIMIT :limit
  SQL
  OutgoingFollows.optional(:after, 'AND id > :after_id')

  IncomingFollows = many <<~SQL
    SELECT * FROM follows WHERE target_account_id = :account_id /*after*/ ORDER BY id LIMIT :limit
  SQL
  IncomingFollows.optional(:after, 'AND id > :after_id')

  OutgoingBlocks = many <<~SQL
    SELECT * FROM blocks WHERE account_id = :account_id /*after*/ ORDER BY id LIMIT :limit
  SQL
  OutgoingBlocks.optional(:after, 'AND id > :after_id')

  IncomingBlocks = many <<~SQL
    SELECT * FROM blocks WHERE target_account_id = :account_id /*after*/ ORDER BY id LIMIT :limit
  SQL
  IncomingBlocks.optional(:after, 'AND id > :after_id')
end
