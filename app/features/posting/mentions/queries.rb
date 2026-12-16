# frozen_string_literal: true

module Posting
  module Mentions
    module Queries
      extend Qsql::Queries

      Silence = exec <<~SQL
        UPDATE mentions m SET silent = TRUE, updated_at = :updated_at
        FROM unnest(:ids::bigint[], :account_ids::bigint[]) AS scanned(id, account_id)
        WHERE m.id = scanned.id AND m.account_id = scanned.account_id
          AND m.status_id = :status_id AND NOT m.silent
      SQL

      ForRecipient = one <<~SQL
        SELECT * FROM mentions
        WHERE status_id = :status_id AND account_id = :account_id
        ORDER BY id LIMIT 1
      SQL
    end
  end
end
