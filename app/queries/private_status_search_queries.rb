# frozen_string_literal: true

module PrivateStatusSearchQueries
  extend Qsql::Queries

  # Candidate discovery only. The Chewy reload decides who may search each document.
  LocalCandidateRows = many <<~SQL.squish
    SELECT statuses.id, COALESCE(statuses.reblog_of_id, statuses.id) AS status_id
    FROM statuses
    WHERE statuses.deleted_at IS NULL AND (statuses.local = :local OR statuses.uri IS NULL) /*after*/
    ORDER BY statuses.id ASC LIMIT :limit
  SQL
  LocalCandidateRows.optional(:after, 'AND statuses.id > :after_id')

  LocalMentionRows = many <<~SQL
    SELECT m.id, m.status_id FROM mentions m
    JOIN accounts a ON a.id = m.account_id
    WHERE a.domain IS NULL AND NOT m.silent /*after*/
    ORDER BY m.id ASC LIMIT :limit
  SQL
  LocalMentionRows.optional(:after, 'AND m.id > :after_id')
end
