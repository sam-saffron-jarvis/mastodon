# frozen_string_literal: true

module FeedVacuum
  module Queries
    extend Qsql::Queries

    InactiveHomePage = many <<~SQL
      SELECT u.id AS cursor_id, u.account_id AS feed_id FROM users u
      WHERE u.confirmed_at IS NOT NULL AND u.current_sign_in_at < :cutoff
      /*after*/ ORDER BY u.id LIMIT :limit
    SQL
    InactiveHomePage.optional(:after, 'AND u.id > :after_id')

    InactiveListPage = many <<~SQL
      SELECT l.id AS cursor_id, l.id AS feed_id FROM lists l
      WHERE l.account_id IN (
        SELECT u.account_id FROM users u
        WHERE u.confirmed_at IS NOT NULL AND u.current_sign_in_at < :cutoff
      )
      /*after*/ ORDER BY l.id LIMIT :limit
    SQL
    InactiveListPage.optional(:after, 'AND l.id > :after_id')
  end
end
