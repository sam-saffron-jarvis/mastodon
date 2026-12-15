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

  # Read both limits from the same snapshot. The day is still the date
  # derived from the database timestamp, not the requesting user's zone.
  LimitCounts = one(<<~SQL).custom_plan
    SELECT COUNT(*) AS total,
           COUNT(*) FILTER (WHERE scheduled_at::date = (:scheduled_at::timestamp)::date) AS daily
    FROM scheduled_statuses
    WHERE account_id = :account_id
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
    WHERE id = :id AND account_id = :account_id
  SQL

  # `has_many :media_attachments, dependent: :nullify` unlinks without a
  # timestamp bump before the row is deleted.
  NullifyMedia = exec(<<~SQL).custom_plan
    UPDATE media_attachments
    SET scheduled_status_id = NULL
    WHERE scheduled_status_id = :id
      AND EXISTS (SELECT 1 FROM scheduled_statuses WHERE id = :id AND account_id = :account_id)
  SQL

  Delete = one(<<~SQL).custom_plan
    DELETE FROM scheduled_statuses
    WHERE id = :id AND (:account_id::bigint IS NULL OR account_id = :account_id)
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
