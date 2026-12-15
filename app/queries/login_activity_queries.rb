module LoginActivityQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(l) AS attributes FROM login_activities l WHERE l.id = :id LIMIT 1'
  fragment :activity_filters, <<~SQL.squish
    WHERE TRUE /*user_id*/ /*user_id_null*/ /*id*/ /*id_null*/ /*success*/ /*authentication_method*/
      /*provider*/ /*created_at_before*/ /*created_at_after*/
  SQL
  Collection = many <<~SQL
    SELECT to_jsonb(l) AS attributes FROM login_activities l {activity_filters} /*order*/ /*limit*/ /*offset*/
  SQL
  Count = value 'SELECT count(*) FROM login_activities l {activity_filters}'

  [Collection, Count].each do |query|
    query.optional(:user_id, 'AND l.user_id = :user_id')
      .optional(:user_id_null, 'AND l.user_id IS NULL')
      .optional(:id, 'AND l.id = :id')
      .optional(:id_null, 'AND FALSE')
      .optional(:success, 'AND l.success = :success')
      .optional(:authentication_method, 'AND l.authentication_method = :authentication_method')
      .optional(:provider, 'AND l.provider = :provider')
      .optional(:created_at_before, 'AND l.created_at < :before_cutoff')
      .optional(:created_at_after, 'AND l.created_at >= :after_cutoff')
  end
  Collection.optional(:recent, order: 'ORDER BY l.id DESC')
    .optional(:ascending, order: 'ORDER BY l.id ASC')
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
  DeleteByIds = exec 'DELETE FROM login_activities WHERE id = ANY(:ids::bigint[])'
  DeleteByUser = exec 'DELETE FROM login_activities WHERE user_id = :user_id'
end
