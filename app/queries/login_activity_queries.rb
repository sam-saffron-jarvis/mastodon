module LoginActivityQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(l) AS attributes FROM login_activities l WHERE l.id = :id LIMIT 1'
  Collection = many <<~SQL
    SELECT to_jsonb(l) AS attributes FROM login_activities l
    WHERE TRUE /*user_id*/ /*id*/ /*success*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:user_id, 'AND l.user_id = :user_id')
    .optional(:id, 'AND l.id = :id')
    .optional(:success, 'AND l.success = :success')
    .optional(:recent, order: 'ORDER BY l.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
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
  DeleteByUser = exec 'DELETE FROM login_activities WHERE user_id = :user_id'
end
