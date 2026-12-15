# frozen_string_literal: true

module Quotes
  module Queries
    extend Qsql::Queries

    CountQuotes = value 'SELECT COUNT(*) FROM quotes'

    # Unlike follows, neither ownership column participates in a unique key.
    # A transfer cannot change approval state, activity identity or counters.
    TransferAuthor = exec 'UPDATE quotes SET account_id = :into, updated_at = :now WHERE account_id = :from_id'
    TransferTarget = exec 'UPDATE quotes SET quoted_account_id = :into, updated_at = :now WHERE quoted_account_id = :from_id'

    FindQuote = one 'SELECT * FROM quotes WHERE id = :id'
    TouchQuote = one 'UPDATE quotes SET updated_at = :updated_at WHERE id = :id RETURNING updated_at'
    QuoteForStatus = one 'SELECT * FROM quotes WHERE status_id = :status_id LIMIT 1'
    QuoteRequestByActivityUri = one <<~SQL
      SELECT * FROM quotes WHERE activity_uri = :activity_uri AND quoted_account_id = :quoted_account_id LIMIT 1
    SQL
    RevocableQuoteByApprovalUri = one <<~SQL
      SELECT * FROM quotes WHERE approval_uri = :approval_uri AND quoted_account_id = :quoted_account_id
        AND state IN (0, 1)
      LIMIT 1
    SQL
    QuoteByAccountAndQuotedStatus = one <<~SQL
      SELECT * FROM quotes WHERE account_id = :account_id AND quoted_status_id = :quoted_status_id LIMIT 1
    SQL
    InsertQuote = one <<~SQL
      INSERT INTO quotes (account_id, activity_uri, approval_uri, legacy, state, created_at, updated_at,
                          quoted_account_id, quoted_status_id, status_id)
      VALUES (:account_id, :activity_uri, :approval_uri, :legacy, :state, :created_at, :updated_at,
              :quoted_account_id, :quoted_status_id, :status_id)
      RETURNING *
    SQL
    UpdateQuote = exec <<~SQL
      UPDATE quotes SET
        account_id = CASE WHEN 'account_id' = ANY(:columns::text[]) THEN :account_id ELSE account_id END,
        activity_uri = CASE WHEN 'activity_uri' = ANY(:columns::text[]) THEN :activity_uri ELSE activity_uri END,
        approval_uri = CASE WHEN 'approval_uri' = ANY(:columns::text[]) THEN :approval_uri ELSE approval_uri END,
        legacy = CASE WHEN 'legacy' = ANY(:columns::text[]) THEN :legacy ELSE legacy END,
        state = CASE WHEN 'state' = ANY(:columns::text[]) THEN :state ELSE state END,
        created_at = CASE WHEN 'created_at' = ANY(:columns::text[]) THEN :created_at ELSE created_at END,
        updated_at = CASE WHEN 'updated_at' = ANY(:columns::text[]) THEN :updated_at ELSE updated_at END,
        quoted_account_id = CASE WHEN 'quoted_account_id' = ANY(:columns::text[]) THEN :quoted_account_id ELSE quoted_account_id END,
        quoted_status_id = CASE WHEN 'quoted_status_id' = ANY(:columns::text[]) THEN :quoted_status_id ELSE quoted_status_id END,
        status_id = CASE WHEN 'status_id' = ANY(:columns::text[]) THEN :status_id ELSE status_id END
      WHERE id = :id
    SQL
    DeleteQuote = exec 'DELETE FROM quotes WHERE id = :id'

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

    AcceptedCount = value 'SELECT count(*) FROM quotes WHERE quoted_status_id = :quoted_status_id AND state = 1'
    UpdateRecipients = many <<~SQL
      SELECT id, account_id, status_id FROM quotes
      WHERE quoted_status_id = :quoted_status_id AND state = 1 /*after*/
      ORDER BY id LIMIT :limit
    SQL
    UpdateRecipients.optional(:after, 'AND id > :after')

    QuoteAccountIdsForQuotedStatus = many 'SELECT account_id FROM quotes WHERE quoted_status_id = :quoted_status_id ORDER BY id'
    LocalQuoteAccountIdsForQuotedStatus = many <<~SQL
      SELECT q.account_id FROM quotes q JOIN accounts a ON a.id = q.account_id
      WHERE q.quoted_status_id = :quoted_status_id AND a.domain IS NULL ORDER BY q.id
    SQL
  end
end
