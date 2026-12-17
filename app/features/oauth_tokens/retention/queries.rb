# frozen_string_literal: true

module OAuthTokens
  module Retention
    module Queries
      extend Qsql::Queries

      DeleteExpired = exec <<~SQL
        DELETE FROM oauth_access_tokens WHERE id IN (
          SELECT id FROM oauth_access_tokens
          WHERE expires_in IS NOT NULL AND created_at + MAKE_INTERVAL(secs => expires_in) < :now
          ORDER BY id LIMIT :batch_size FOR UPDATE
        )
      SQL
      DeleteRevoked = exec <<~SQL
        DELETE FROM oauth_access_tokens WHERE id IN (
          SELECT id FROM oauth_access_tokens WHERE revoked_at < :now ORDER BY id LIMIT :batch_size FOR UPDATE
        )
      SQL

      ClearLastUsedIp = exec <<~SQL
        UPDATE oauth_access_tokens SET last_used_ip = NULL WHERE id IN (
          SELECT id FROM oauth_access_tokens WHERE last_used_at < :before AND last_used_ip IS NOT NULL
          ORDER BY id LIMIT :batch_size FOR UPDATE
        )
      SQL
    end
  end
end
