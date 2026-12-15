# frozen_string_literal: true

module Posting
  module Federation
    module Queries
      extend Qsql::Queries

      FollowerInboxes = column <<~SQL
        SELECT DISTINCT COALESCE(NULLIF(a.shared_inbox_url, ''), a.inbox_url) AS inbox_url
        FROM follows f JOIN accounts a ON a.id = f.account_id
        WHERE f.target_account_id = ANY(:target_account_ids::bigint[]) AND a.protocol = 1
      SQL
    end
  end
end
