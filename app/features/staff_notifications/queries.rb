# frozen_string_literal: true

module StaffNotifications
  module Queries
    extend Qsql::Queries

    fragment :recipients, <<~SQL
      WHERE u.role_id = ANY(:role_ids::bigint[]) AND (:after_id::bigint IS NULL OR u.id > :after_id)
      ORDER BY u.id LIMIT :limit
    SQL

    Users = many <<~SQL
      SELECT u.id, to_jsonb(u) AS user_attributes FROM users u {recipients}
    SQL

    UsersAndAccounts = many <<~SQL
      SELECT u.id, to_jsonb(u) AS user_attributes, to_jsonb(a) - 'private_key' AS account_attributes
      FROM users u LEFT JOIN accounts a ON a.id = u.account_id {recipients}
    SQL

    AccountIds = many <<~SQL
      SELECT u.id, u.account_id FROM users u {recipients}
    SQL

    Preferences = many <<~SQL
      SELECT u.id, u.account_id, u.settings FROM users u {recipients}
    SQL

    # Older mail jobs carry a GlobalID for an Account, not an integer. Read
    # the recipient in the same snapshot, without loading their credentials.
    MailRecipients = many <<~SQL
      SELECT u.id, u.account_id, u.settings, to_jsonb(a) - 'private_key' AS account_attributes
      FROM users u LEFT JOIN accounts a ON a.id = u.account_id
      {recipients}
    SQL

    ActiveModerator = value <<~SQL
      SELECT EXISTS (SELECT 1 FROM users WHERE role_id = ANY(:role_ids::bigint[]) AND current_sign_in_at >= :cutoff)
    SQL
  end
end
