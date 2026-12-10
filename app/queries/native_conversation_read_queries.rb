# frozen_string_literal: true

module NativeConversationReadQueries
  extend Qsql::Queries

  Owned = one 'SELECT * FROM account_conversations WHERE account_id = :account_id AND id = :id LIMIT 1'
end
