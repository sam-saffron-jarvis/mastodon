# frozen_string_literal: true

module Posting
  module TaggedCollections
    module Queries
      extend Qsql::Queries

      KeptStatusId = value 'SELECT id FROM statuses WHERE id = :id AND deleted_at IS NULL'

      ResolutionTarget = one <<~SQL
        SELECT s.id AS kept_status_id, t.id, t.ap_type, t.object_type, t.object_id AS tagged_object_id,
               t.uri, t.status_id, t.created_at, t.updated_at
        FROM statuses s LEFT JOIN tagged_objects t
          ON t.status_id = s.id AND t.object_type = 'Collection' AND t.object_id = :collection_id
        WHERE s.id = :id AND s.deleted_at IS NULL
        LIMIT 1
      SQL

      DeleteByIds = exec 'DELETE FROM tagged_objects WHERE id = ANY(:ids::bigint[])'

      KnownSearchableDomains = column <<~SQL
        SELECT domain FROM instances
        WHERE domain = ANY(:domains::varchar[])
          AND domain NOT IN (SELECT domain FROM domain_blocks)
      SQL
    end
  end
end
