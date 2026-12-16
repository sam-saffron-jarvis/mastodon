# frozen_string_literal: true

module OAuthTokens
  module Reuse
    module Queries
      extend Qsql::Queries

      Candidates = many <<~SQL
        SELECT t.id, t.application_id, t.created_at, t.expires_in, t.last_used_at,
               t.last_used_ip::text AS last_used_ip, t.refresh_token, t.resource_owner_id,
               t.revoked_at, t.scopes, t.token
        FROM oauth_access_tokens t
        WHERE t.application_id IS NOT DISTINCT FROM :application_id::bigint AND t.revoked_at IS NULL
          AND (t.resource_owner_id = :resource_owner_id OR (t.resource_owner_id IS NULL AND :resource_owner_id::bigint IS NULL))
          /*unexpired*/ /*after*/
        ORDER BY t.id LIMIT :limit
      SQL
      Candidates.optional(:unexpired, 'AND (t.expires_in IS NULL OR t.created_at + MAKE_INTERVAL(secs => t.expires_in) >= :now)')
        .optional(:after, 'AND t.id > :after_id')
    end
  end
end
