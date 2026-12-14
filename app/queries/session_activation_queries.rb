module SessionActivationQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.id = :id LIMIT 1'
  FindBySessionId = one 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.session_id = :session_id LIMIT 1'
  ByUser = many 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.user_id = :user_id ORDER BY s.id DESC'
  ByUserExceptSession = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id AND s.session_id <> :session_id ORDER BY s.id DESC
  SQL
  Exclusive = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id AND s.session_id <> :session_id
  SQL
  Latest = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id ORDER BY s.id DESC LIMIT :limit OFFSET :offset
  SQL
  ExistsSession = value 'SELECT 1 AS one FROM session_activations WHERE session_id = :session_id LIMIT 1'
  Insert = one <<~SQL
    INSERT INTO session_activations (ip, user_agent, created_at, updated_at, access_token_id, session_id, user_id, web_push_subscription_id)
    VALUES (:ip, :user_agent, :created_at, :updated_at, :access_token_id, :session_id, :user_id, :web_push_subscription_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO session_activations (id, ip, user_agent, created_at, updated_at, access_token_id, session_id, user_id, web_push_subscription_id)
    VALUES (:id, :ip, :user_agent, :created_at, :updated_at, :access_token_id, :session_id, :user_id, :web_push_subscription_id)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE session_activations SET ip = :ip::text::inet, user_agent = :user_agent, updated_at = :updated_at,
      access_token_id = :access_token_id, session_id = :session_id, user_id = :user_id,
      web_push_subscription_id = :web_push_subscription_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM session_activations WHERE id = :id'
  DeleteByUser = exec 'DELETE FROM session_activations WHERE user_id = :user_id'
  DeleteBySessionId = exec 'DELETE FROM session_activations WHERE session_id = :session_id'
  DeleteByIds = exec 'DELETE FROM session_activations WHERE id = ANY(:ids::bigint[])'
end
