# frozen_string_literal: true

module Admin
  module CollectionQueries
    extend Qsql::Queries

    Count = value 'SELECT count(*) FROM collections WHERE account_id = :account_id'
    Page = many <<~SQL
      SELECT * FROM collections
      WHERE account_id = :account_id
      ORDER BY id DESC LIMIT :limit OFFSET :offset
    SQL
  end
end
