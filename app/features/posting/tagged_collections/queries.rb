# frozen_string_literal: true

module Posting
  module TaggedCollections
    module Queries
      extend Qsql::Queries

      KeptStatusId = value 'SELECT id FROM statuses WHERE id = :id AND deleted_at IS NULL'

      Resolve = value <<~SQL
        INSERT INTO tagged_objects (status_id, object_type, object_id, ap_type, created_at, updated_at)
        SELECT id, 'Collection', :collection_id, 'FeaturedCollection', :now, :now
        FROM (SELECT id FROM statuses WHERE id = :id AND deleted_at IS NULL FOR UPDATE) kept
        ON CONFLICT (status_id, object_type, object_id) WHERE object_type IS NOT NULL AND object_id IS NOT NULL
        DO UPDATE SET ap_type = EXCLUDED.ap_type, updated_at = EXCLUDED.updated_at
        RETURNING id
      SQL

      Attach = many <<~SQL
        INSERT INTO tagged_objects (status_id, object_type, object_id, ap_type, uri, created_at, updated_at)
        SELECT :status_id, 'Collection', object_id, 'FeaturedCollection', uri, :now, :now
        FROM unnest(:object_ids::bigint[], :uris::varchar[]) AS links(object_id, uri)
        /*refresh*/
        RETURNING id, uri, created_at, updated_at
      SQL
      Attach.optional(:refresh, <<~SQL)
        ON CONFLICT (status_id, uri) WHERE uri IS NOT NULL
        DO UPDATE SET object_type = EXCLUDED.object_type, object_id = EXCLUDED.object_id,
                      ap_type = EXCLUDED.ap_type, updated_at = EXCLUDED.updated_at
      SQL
      Attach.variant(:refresh)

      DeleteByIds = exec 'DELETE FROM tagged_objects WHERE status_id = :status_id AND id = ANY(:ids::bigint[])'

      KnownSearchableDomains = column <<~SQL
        SELECT domain FROM instances
        WHERE domain = ANY(:domains::varchar[])
          AND domain NOT IN (SELECT domain FROM domain_blocks)
      SQL
    end
  end
end
