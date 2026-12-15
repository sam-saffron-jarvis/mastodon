# frozen_string_literal: true

module UserInviteRequestQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(r) AS attributes FROM user_invite_requests r WHERE r.id = :id LIMIT 1'
  FindByUserId = one 'SELECT to_jsonb(r) AS attributes FROM user_invite_requests r WHERE r.user_id = :user_id LIMIT 1'
  Insert = one <<~SQL.squish
    INSERT INTO user_invite_requests (text, created_at, updated_at, user_id)
    VALUES (:text, :created_at, :updated_at, :user_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL.squish
    INSERT INTO user_invite_requests (id, text, created_at, updated_at, user_id)
    VALUES (:id, :text, :created_at, :updated_at, :user_id)
    RETURNING id, created_at, updated_at
  SQL
  Delete = exec 'DELETE FROM user_invite_requests WHERE id = :id'
  DeleteByUser = exec 'DELETE FROM user_invite_requests WHERE user_id = :user_id'
end
