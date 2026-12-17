# frozen_string_literal: true

module NativeAccountStatusQueries
  extend Qsql::Queries

  ExcludedAccounts = column <<~SQL
    SELECT target_account_id FROM blocks WHERE account_id = :viewer_id
    UNION ALL SELECT account_id FROM blocks WHERE target_account_id = :viewer_id
    UNION ALL SELECT target_account_id FROM mutes WHERE account_id = :viewer_id
  SQL

  ExcludedDomains = column 'SELECT domain FROM account_domain_blocks WHERE account_id = :viewer_id'
end
