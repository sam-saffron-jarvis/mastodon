# frozen_string_literal: true

module Relationships::Follow::Queries
  extend Qsql::Queries

  FindPair = one <<~SQL
    SELECT id, account_id, target_account_id, uri, show_reblogs, notify, languages, created_at, updated_at
    FROM follows
    WHERE account_id = :account_id AND target_account_id = :target_account_id
  SQL
end
