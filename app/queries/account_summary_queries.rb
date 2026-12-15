# frozen_string_literal: true

module AccountSummaryQueries
  extend Qsql::Queries

  COLUMNS = 'account_id, language, sensitive'

  Find = one "SELECT #{COLUMNS} FROM account_summaries WHERE account_id = :account_id LIMIT 1"
  AnySummaries = value 'SELECT 1 AS one FROM account_summaries LIMIT 1'

  Localized = many <<~SQL
    SELECT #{COLUMNS} FROM account_summaries
    ORDER BY CASE WHEN language IS NOT DISTINCT FROM :locale THEN 0 ELSE 1 END, account_id ASC
  SQL

  Upsert = one <<~SQL
    INSERT INTO account_summaries (account_id, language, sensitive)
    VALUES (:account_id, :language, :sensitive)
    ON CONFLICT (account_id) DO UPDATE SET language = EXCLUDED.language, sensitive = EXCLUDED.sensitive
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM account_summaries WHERE account_id = :account_id'
  RefreshDelete = exec <<~SQL
    DELETE FROM account_summaries
    WHERE NOT EXISTS (
      SELECT 1 FROM accounts
      WHERE accounts.id = account_summaries.account_id
        AND accounts.suspended_at IS NULL
        AND accounts.requested_deletion_at IS NULL
        AND accounts.silenced_at IS NULL
        AND accounts.moved_to_account_id IS NULL
        AND accounts.discoverable = TRUE
        AND accounts.locked = FALSE
    )
  SQL

  RefreshIds = many <<~SQL
    SELECT accounts.id FROM accounts
    LEFT JOIN account_stats s ON s.account_id = accounts.id
    WHERE accounts.suspended_at IS NULL
      AND accounts.requested_deletion_at IS NULL
      AND accounts.silenced_at IS NULL
      AND accounts.moved_to_account_id IS NULL
      AND accounts.discoverable = TRUE
      AND accounts.locked = FALSE
      /*after_id*/
      /*recent_only*/
    ORDER BY accounts.id ASC
    LIMIT :limit
  SQL
  RefreshIds.optional(:after_id, 'AND accounts.id > :after_id')
    .optional(:recent_only, 'AND s.last_status_at >= :since')

  RefreshUpsert = exec <<~SQL
    INSERT INTO account_summaries (account_id, language, sensitive)
      SELECT
        accounts.id AS account_id,
        mode() WITHIN GROUP (ORDER BY language ASC) AS language,
        mode() WITHIN GROUP (ORDER BY sensitive ASC) AS sensitive
      FROM accounts
      CROSS JOIN LATERAL (
        SELECT
          s.language,
          s.sensitive
        FROM (
          SELECT
            statuses.language,
            statuses.sensitive,
            statuses.reblog_of_id
          FROM statuses
          WHERE statuses.account_id = accounts.id
            AND statuses.deleted_at IS NULL
          ORDER BY statuses.id DESC
          LIMIT 1000
        ) s
        WHERE s.reblog_of_id IS NULL
        LIMIT 20
      ) t0
      WHERE accounts.id = ANY(:ids::bigint[])
      GROUP BY accounts.id
    ON CONFLICT (account_id) DO UPDATE SET language = EXCLUDED.language, sensitive = EXCLUDED.sensitive
  SQL
end
