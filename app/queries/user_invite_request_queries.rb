# frozen_string_literal: true

module UserInviteRequestQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(r) AS attributes FROM user_invite_requests r WHERE r.id = :id LIMIT 1'
  FindByUserId = one 'SELECT to_jsonb(r) AS attributes FROM user_invite_requests r WHERE r.user_id = :user_id LIMIT 1'
  Collection = many <<~SQL.squish
    SELECT to_jsonb(r) AS attributes FROM user_invite_requests r
    WHERE TRUE /*id*/ /*id_null*/ /*user_id*/ /*user_id_null*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND r.id = :id')
    .optional(:id_null, 'AND FALSE')
    .optional(:user_id, 'AND r.user_id = :user_id')
    .optional(:user_id_null, 'AND r.user_id IS NULL')
    .optional(:by_id_asc, order: 'ORDER BY r.id ASC')
    .optional(:by_id_desc, order: 'ORDER BY r.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Count = value 'SELECT count(*) FROM user_invite_requests r'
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
  UpdateAll = one <<~SQL.squish
    UPDATE user_invite_requests SET text = :text, updated_at = :updated_at, user_id = :user_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM user_invite_requests WHERE id = :id'
  DeleteByIds = exec 'DELETE FROM user_invite_requests WHERE id = ANY(:ids::bigint[])'
  DeleteByUser = exec 'DELETE FROM user_invite_requests WHERE user_id = :user_id'
end
