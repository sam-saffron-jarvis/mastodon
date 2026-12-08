# frozen_string_literal: true

module StatusSearchQueries
  extend Qsql::Queries

  PublicCandidateIds = column(<<~SQL.squish)
    SELECT s.id
    FROM statuses s INNER JOIN accounts a ON a.id = s.account_id
    WHERE s.deleted_at IS NULL AND s.reblog_of_id IS NULL AND s.visibility = :visibility
      AND a.indexable = :indexable /*after*/
    ORDER BY s.id ASC LIMIT :limit
  SQL
  PublicCandidateIds.optional(:after, 'AND s.id > :after_id')
end
