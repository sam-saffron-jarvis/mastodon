# frozen_string_literal: true

module PreviewCardAttributionQueries
  extend Qsql::Queries

  Owner = one 'SELECT id, array_to_json(attribution_domains) AS domains FROM accounts WHERE id = :id'

  Recent = many <<~SQL.squish
    SELECT id, url FROM preview_cards
    WHERE unverified_author_account_id = :account_id
    ORDER BY id DESC LIMIT :limit
  SQL

  Batch = many <<~SQL
    SELECT id, url FROM preview_cards
    WHERE unverified_author_account_id = :account_id
      AND id > :after_id
    ORDER BY id ASC
    LIMIT :limit
  SQL

  # A different worker may have reassigned the card since candidate selection.
  UpdateAttribution = exec <<~SQL
    UPDATE preview_cards
    SET author_account_id = :account_id, unverified_author_account_id = NULL
    WHERE unverified_author_account_id = :account_id
      AND id = ANY(:ids::bigint[])
  SQL
end
