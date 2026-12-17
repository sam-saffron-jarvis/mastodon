# frozen_string_literal: true

module ApplicationRegistrations
  module Queries
    extend Qsql::Queries

    RegisteredUsers = many <<~SQL
      SELECT to_jsonb(u) AS user_attributes FROM users u
      WHERE u.created_by_application_id = :application_id
      ORDER BY u.id
    SQL
  end
end
