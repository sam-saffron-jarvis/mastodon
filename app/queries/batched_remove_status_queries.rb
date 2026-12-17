# frozen_string_literal: true

module BatchedRemoveStatusQueries
  extend Qsql::Queries

  DeleteStatusesByIds = exec 'DELETE FROM statuses WHERE id = ANY(:ids::bigint[])'

  RemoteStatusesToVacuum = many <<~SQL
    SELECT s.* FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE s.id < :cutoff_id AND s.deleted_at IS NULL AND a.domain IS NOT NULL /*after*/
    ORDER BY s.id LIMIT :limit
  SQL
  RemoteStatusesToVacuum.optional(:after, 'AND s.id > :after_id')

  DeleteVacuumedStatuses = exec <<~SQL
    DELETE FROM statuses s USING accounts a
    WHERE s.account_id = a.id AND a.domain IS NOT NULL AND s.deleted_at IS NULL
      AND s.id = ANY(:ids::bigint[])
  SQL

  DeletePreviewCardsStatusesByStatusIds = exec <<~SQL
    DELETE FROM preview_cards_statuses WHERE status_id = ANY(:ids::bigint[])
  SQL
end
