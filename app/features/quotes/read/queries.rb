# frozen_string_literal: true

module Quotes::Read::Queries
  extend Qsql::Queries

  AcceptedPage = many <<~SQL
    SELECT s.*, to_jsonb(q) AS quote_record
    FROM statuses s
    JOIN quotes q ON q.status_id = s.id
    WHERE q.quoted_status_id = :quoted_status_id AND q.state = 1 AND s.deleted_at IS NULL
      /*excluded_accounts*/ /*max_id*/ /*since_id*/
    ORDER BY s.id DESC, q.id DESC
    LIMIT :limit
  SQL
  AcceptedPage.optional(:excluded_accounts, 'AND s.account_id <> ALL(:excluded_account_ids::bigint[])')
              .optional(:max_id, 'AND q.id < :max_id')
              .optional(:since_id, 'AND q.id > :since_id')

  ForRevocation = one <<~SQL
    SELECT q.* FROM quotes q
    WHERE q.quoted_status_id = :quoted_status_id AND q.status_id = :status_id
  SQL

  AcceptedAuthorization = one <<~SQL
    SELECT q.*, to_jsonb(quoting) AS quoting_status, to_jsonb(quoted) AS quoted_status
    FROM quotes q
    JOIN statuses quoting ON quoting.id = q.status_id AND quoting.deleted_at IS NULL
    JOIN statuses quoted ON quoted.id = q.quoted_status_id AND quoted.deleted_at IS NULL
    WHERE q.id = :id AND q.quoted_account_id = :quoted_account_id AND q.state = 1
  SQL
end
