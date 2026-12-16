# frozen_string_literal: true

module Posting::TaggedCollections::Queries
  extend Qsql::Queries

  DeleteByIds = exec 'DELETE FROM tagged_objects WHERE id = ANY(:ids::bigint[])'

  KnownSearchableDomains = column <<~SQL
    SELECT domain FROM instances
    WHERE domain = ANY(:domains::varchar[])
      AND domain NOT IN (SELECT domain FROM domain_blocks)
  SQL
end
