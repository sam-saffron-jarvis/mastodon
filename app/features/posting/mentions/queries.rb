# frozen_string_literal: true

module Posting
  module Mentions
    module Queries
      extend Qsql::Queries

      Silence = exec <<~SQL
        UPDATE mentions SET silent = TRUE, updated_at = :updated_at
        WHERE id = ANY(:ids::bigint[]) AND NOT silent
      SQL

      ForRecipient = one <<~SQL
        SELECT * FROM mentions
        WHERE status_id = :status_id AND account_id = :account_id
        ORDER BY id LIMIT 1
      SQL
    end
  end
end
