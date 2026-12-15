# frozen_string_literal: true

# Every scheduled_statuses statement in the application. The ScheduledStatus
# ActiveRecord model is retired; this module is the only SQL surface for the
# table. MediaAttachment writes stay in the MediaAttachment model.
module NativeScheduledStatusQueries
  extend Qsql::Queries

  # rubocop:disable Rails/SquishedSQLHeredocs -- Also loaded by qsql without Active Support.

  # The same projection and ordering as `Paginable#to_a_paginated_by_id`.
  # `before`, `since` and `forward` reproduce the stock cursor predicates.
  Page = many(<<~SQL)
    SELECT id, account_id, params, scheduled_at
    FROM scheduled_statuses
    WHERE account_id = :account_id /*before*/ /*after*/
    ORDER BY id /*direction*/
    LIMIT :limit
  SQL

  # `current_account.scheduled_statuses.find(params[:id])`
  OwnedById = one(<<~SQL)
    SELECT id, account_id, params, scheduled_at
    FROM scheduled_statuses
    WHERE account_id = :account_id AND id = :id
    LIMIT 1
  SQL

  # `ScheduledStatus.find(scheduled_status_id)` from the publisher.
  ById = one(<<~SQL)
    SELECT id, account_id, params, scheduled_at
    FROM scheduled_statuses
    WHERE id = :id
    LIMIT 1
  SQL

  # Match stock's unnamed validation and write statements: a first use must
  # not need a separate Parse/Sync on each database connection.
  # `validate_total_limit`
  TotalCount = value(<<~SQL).custom_plan
    SELECT COUNT(*)
    FROM scheduled_statuses
    WHERE account_id = :account_id
  SQL

  # `validate_daily_limit`: the retired model compared the server-side date.
  DailyCount = value(<<~SQL).custom_plan
    SELECT COUNT(*)
    FROM scheduled_statuses
    WHERE account_id = :account_id
      AND scheduled_at::date = (:scheduled_at::timestamp)::date
  SQL

  # The retired model let the columns and sequence supply everything else.
  Insert = one(<<~SQL).custom_plan
    INSERT INTO scheduled_statuses (account_id, params, scheduled_at)
    VALUES (:account_id, :params, :scheduled_at)
    RETURNING id
  SQL

  # `update!(scheduled_at:)` only writes when the cast value changed.
  Update = exec(<<~SQL).custom_plan
    UPDATE scheduled_statuses
    SET scheduled_at = :scheduled_at
    WHERE id = :id
  SQL

  # `has_many :media_attachments, dependent: :nullify` unlinks without a
  # timestamp bump before the row is deleted.
  NullifyMedia = exec(<<~SQL).custom_plan
    UPDATE media_attachments
    SET scheduled_status_id = NULL
    WHERE scheduled_status_id = :id
  SQL

  Delete = one(<<~SQL).custom_plan
    DELETE FROM scheduled_statuses
    WHERE id = :id
    RETURNING id, account_id, params, scheduled_at
  SQL

  # `DeleteAccountService`'s scoped `in_batches.delete_all`: select a concrete
  # primary-key page, then delete those exact IDs without row callbacks.
  PurgeBatchIds = column <<~SQL
    SELECT id FROM scheduled_statuses WHERE account_id = :account_id /*after*/ ORDER BY id LIMIT :limit
  SQL
  PurgeBatchIds.optional(:after, 'AND id > :last_id')

  DeleteBatch = exec <<~SQL
    DELETE FROM scheduled_statuses WHERE account_id = :account_id AND id = ANY(:ids)
  SQL

  # `ScheduledStatus.where(scheduled_at: ..time_due_at).find_each`.
  Due = many(<<~SQL)
    SELECT id, scheduled_at
    FROM scheduled_statuses
    WHERE scheduled_at <= :due_at /*after*/
    ORDER BY id ASC
    LIMIT :limit
  SQL

  Page.optional(:before, before: 'AND id < :max_id')
    .optional(:since, after: 'AND id > :since_id')
    .optional(:backward, direction: 'DESC')
    .optional(:forward, after: 'AND id > :min_id', direction: 'ASC')

  Due.optional(:after, after: 'AND id > :last_id')

  # Register reachable variants for the railtie's boot-time type check.
  # Nothing is prepared on a session or executed against data at boot.
  Page.variant(:backward)
  Page.variant(:backward, :before)
  Page.variant(:backward, :since)
  Page.variant(:backward, :before, :since)
  Page.variant(:forward)
  Page.variant(:forward, :before)
  Due.variant(:after)
  PurgeBatchIds.variant(:after)

  # rubocop:enable Rails/SquishedSQLHeredocs
end
