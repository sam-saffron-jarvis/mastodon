# frozen_string_literal: true

module LoginActivityQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(l) AS attributes FROM login_activities l WHERE l.id = :id LIMIT 1'
  RecentPageForUser = many <<~SQL
    SELECT to_jsonb(l) AS attributes FROM login_activities l
    WHERE l.user_id = :user_id ORDER BY l.id DESC LIMIT :limit OFFSET :offset
  SQL
  Count = value 'SELECT count(*) AS count FROM login_activities'
  CountForUser = value 'SELECT count(*) AS count FROM login_activities WHERE user_id = :user_id'
  CountForUserByOutcome = value <<~SQL
    SELECT count(*) AS count FROM login_activities WHERE user_id = :user_id AND success IS NOT DISTINCT FROM :success::boolean
  SQL
  ExpiredBatch = many <<~SQL
    SELECT id FROM login_activities WHERE created_at < :cutoff AND id <= :max_id ORDER BY id DESC LIMIT 1000
  SQL
  Insert = one <<~SQL
    INSERT INTO login_activities (authentication_method, failure_reason, ip, provider, success, user_agent, created_at, user_id)
    VALUES (:authentication_method, :failure_reason, :ip, :provider, :success, :user_agent, :created_at, :user_id)
    RETURNING id, created_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO login_activities (id, authentication_method, failure_reason, ip, provider, success, user_agent, created_at, user_id)
    VALUES (:id, :authentication_method, :failure_reason, :ip, :provider, :success, :user_agent, :created_at, :user_id)
    RETURNING id, created_at
  SQL
  Delete = exec 'DELETE FROM login_activities WHERE id = :id'
  DeleteByIds = exec 'DELETE FROM login_activities WHERE id = ANY(:ids::bigint[]) AND created_at < :cutoff'
  DeleteByUser = exec 'DELETE FROM login_activities WHERE user_id = :user_id'
end
