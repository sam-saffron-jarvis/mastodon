# frozen_string_literal: true

module UserInviteRequestQueries
  extend Qsql::Queries

  FindByUserId = one 'SELECT to_jsonb(r) AS attributes FROM user_invite_requests r WHERE r.user_id = :user_id LIMIT 1'
  Insert = one <<~SQL
    INSERT INTO user_invite_requests (text, created_at, updated_at, user_id)
    VALUES (:text, :created_at, :updated_at, :user_id)
    RETURNING id, created_at, updated_at
  SQL
end
