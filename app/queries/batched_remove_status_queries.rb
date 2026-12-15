# frozen_string_literal: true

module BatchedRemoveStatusQueries
  extend Qsql::Queries

  DeleteStatusesByIds = exec 'DELETE FROM statuses WHERE id = ANY(:ids::bigint[])'

  DeletePreviewCardsStatusesByStatusIds = exec <<~SQL
    DELETE FROM preview_cards_statuses WHERE status_id = ANY(:ids::bigint[])
  SQL
end
