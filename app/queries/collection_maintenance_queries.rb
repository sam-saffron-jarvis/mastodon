# frozen_string_literal: true

module CollectionMaintenanceQueries
  extend Qsql::Queries

  MaxId = value 'SELECT MAX(id) FROM collections'

  AffectedRemoteCollections = many <<~SQL
    SELECT c.* FROM collections c
    JOIN accounts a ON a.id = c.account_id
    WHERE c.local = FALSE
      AND substring(c.uri from '/ap/users/\\d+/') <> substring(a.collections_url from '/ap/users/\\d+/')
      /*from_id*/
    ORDER BY c.id ASC
  SQL
  AffectedRemoteCollections.optional(:from_id, 'AND c.id >= :from_id')
end
