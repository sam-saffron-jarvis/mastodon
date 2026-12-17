# frozen_string_literal: true

module SearchIndexQueries
  extend Qsql::Queries

  EstimatedRows = value <<~SQL
    SELECT GREATEST(TRUNC(reltuples), 0)::bigint FROM pg_class WHERE oid = to_regclass(:relation)
  SQL

  ExistingInstances = column 'SELECT domain FROM instances WHERE domain = ANY(:ids::text[])'
  ExistingAccounts = column 'SELECT id FROM accounts WHERE id = ANY(:ids::bigint[])'
  ExistingTags = column 'SELECT id FROM tags WHERE id = ANY(:ids::bigint[])'
  ExistingStatuses = column 'SELECT id FROM statuses WHERE deleted_at IS NULL AND id = ANY(:ids::bigint[])'
end
