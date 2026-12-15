module IdentityQueries
  extend Qsql::Queries

  Count = value 'SELECT count(*) FROM identities'
  Find = one 'SELECT to_jsonb(i) AS attributes FROM identities i WHERE i.id = :id LIMIT 1'
  FindByUidProvider = one 'SELECT to_jsonb(i) AS attributes FROM identities i WHERE i.uid = :uid AND i.provider = :provider LIMIT 1'
  CountForLogin = value 'SELECT count(*) FROM identities WHERE uid = :uid AND provider = :provider'
  FirstForUser = one 'SELECT to_jsonb(i) AS attributes FROM identities i WHERE i.user_id = :user_id ORDER BY i.id LIMIT 1'
  ProviderLinked = value 'SELECT 1 AS one FROM identities WHERE user_id = :user_id AND provider = :provider LIMIT 1'
  LinkUnassigned = one <<~SQL
    UPDATE identities SET user_id = :user_id, updated_at = :updated_at
    WHERE id = :id AND user_id IS NULL
    RETURNING updated_at
  SQL
  ExistsUidProviderExcept = value 'SELECT 1 AS one FROM identities WHERE uid = :uid AND provider = :provider AND id <> :id LIMIT 1'
  Insert = one <<~SQL
    INSERT INTO identities (provider, uid, user_id, created_at, updated_at)
    VALUES (:provider, :uid, :user_id, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO identities (id, provider, uid, user_id, created_at, updated_at)
    VALUES (:id, :provider, :uid, :user_id, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE identities SET provider = :provider, uid = :uid, user_id = :user_id, updated_at = :updated_at
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM identities WHERE id = :id'
end
