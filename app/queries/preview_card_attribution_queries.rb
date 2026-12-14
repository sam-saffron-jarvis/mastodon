# frozen_string_literal: true

module PreviewCardAttributionQueries
  extend Qsql::Queries

  Batch = many <<~SQL
    SELECT * FROM preview_cards
    WHERE unverified_author_account_id = :account_id
      AND id > :after_id
    ORDER BY id ASC
    LIMIT :limit
  SQL

  UpdateAttribution = exec <<~SQL
    UPDATE preview_cards
    SET author_account_id = :author_account_id, unverified_author_account_id = NULL
    WHERE unverified_author_account_id = :account_id
      AND id = ANY(:ids::bigint[])
  SQL
end
