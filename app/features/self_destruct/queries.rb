# frozen_string_literal: true

module SelfDestruct
  module Queries
    extend Qsql::Queries

    PendingLocalAccounts = value <<~SQL
      SELECT COUNT(*) FROM accounts a
      WHERE a.domain IS NULL AND (a.requested_deletion_at IS NULL OR EXISTS (
        SELECT 1 FROM account_deletion_requests d WHERE d.account_id = a.id
      ))
    SQL
  end
end
