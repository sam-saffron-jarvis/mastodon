# frozen_string_literal: true

module TaggedCollectionStatusQueries
  extend Qsql::Queries

  KeptId = value 'SELECT id FROM statuses WHERE id = :id AND deleted_at IS NULL'
end
