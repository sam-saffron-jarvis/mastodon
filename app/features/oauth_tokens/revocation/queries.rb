# frozen_string_literal: true

module OAuthTokens
  module Revocation
    module Queries
      extend Qsql::Queries

      RevokeForOwner = column <<~SQL
        UPDATE oauth_access_tokens SET revoked_at = :now WHERE id IN (
          SELECT id FROM oauth_access_tokens WHERE resource_owner_id = :resource_owner_id
            AND (:before_id::bigint IS NULL OR id < :before_id)
          ORDER BY id DESC LIMIT :batch_size FOR UPDATE
        ) RETURNING id
      SQL

      StreamingIds = column <<~SQL
        SELECT id FROM oauth_access_tokens WHERE application_id = :application_id /*owner*/ /*after*/
        ORDER BY id LIMIT :limit
      SQL
      StreamingIds.optional(:owner, 'AND resource_owner_id = :resource_owner_id').optional(:after, 'AND id > :after_id')
    end
  end
end
