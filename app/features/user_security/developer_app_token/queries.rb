# frozen_string_literal: true

module UserSecurity
  module DeveloperAppToken
    module Queries
      extend Qsql::Queries

      FirstToken = value <<~SQL
        SELECT token FROM oauth_access_tokens
        WHERE application_id = :application_id AND resource_owner_id = :owner_id
        ORDER BY id LIMIT 1
      SQL
    end
  end
end
