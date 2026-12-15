# frozen_string_literal: true

module Quotes::Queries
  extend Qsql::Queries

  AcceptedCount = value 'SELECT count(*) FROM quotes WHERE quoted_status_id = :quoted_status_id AND state = 1'
  UpdateRecipients = many <<~SQL
    SELECT id, account_id, status_id FROM quotes
    WHERE quoted_status_id = :quoted_status_id AND state = 1 /*after*/
    ORDER BY id LIMIT :limit
  SQL
  UpdateRecipients.optional(:after, 'AND id > :after')
end
