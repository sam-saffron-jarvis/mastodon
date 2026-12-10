# frozen_string_literal: true

module NativeConversationIndexQueries
  extend Qsql::Queries

  # Keep the Rails cursor (last status, not conversation ID) and sort order.
  Page = many(<<~SQL)
    SELECT account_conversations.* FROM account_conversations
    WHERE account_id = :account_id /*min_id*/ /*max_id*/
    /*order*/ LIMIT :limit
  SQL
  Page.optional(:min_id, 'AND last_status_id > :min_id')
  Page.optional(:max_id, 'AND last_status_id < :max_id')
  Page.optional(:newer, order: 'ORDER BY last_status_id ASC')
  Page.optional(:older, order: 'ORDER BY last_status_id DESC')
end
