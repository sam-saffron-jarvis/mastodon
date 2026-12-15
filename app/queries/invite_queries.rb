module InviteQueries
  extend Qsql::Queries

  AdminCount = value 'SELECT count(*) FROM invites i WHERE TRUE /*available*/ /*expired*/'
  AdminPage = many <<~SQL
    SELECT to_jsonb(i) AS attributes FROM invites i WHERE TRUE /*available*/ /*expired*/
    ORDER BY i.created_at DESC, i.id DESC LIMIT :limit OFFSET :offset
  SQL
  [AdminPage, AdminCount].each do |query|
    query.optional(:available, 'AND (i.expires_at IS NULL OR i.expires_at >= :now)')
      .optional(:expired, 'AND i.expires_at IS NOT NULL AND i.expires_at < :now')
  end
  CountByUser = value 'SELECT count(*) FROM invites WHERE user_id = :user_id'
  Unbounded = value 'SELECT EXISTS (SELECT 1 FROM invites WHERE expires_at IS NULL)'
  ExpireAvailable = exec <<~SQL
    UPDATE invites SET expires_at = :now, updated_at = :now WHERE expires_at IS NULL OR expires_at >= :now
  SQL
  Expire = one 'UPDATE invites SET expires_at = :now, updated_at = :now WHERE id = :id RETURNING expires_at, updated_at'

  Find = one 'SELECT to_jsonb(i) AS attributes FROM invites i WHERE i.id = :id LIMIT 1'
  FindByCode = one 'SELECT to_jsonb(i) AS attributes FROM invites i WHERE i.code = :code LIMIT 1'
  ByUser = many 'SELECT to_jsonb(i) AS attributes FROM invites i WHERE i.user_id = :user_id ORDER BY i.id'
  Collection = many <<~SQL
    SELECT to_jsonb(i) AS attributes FROM invites i
    WHERE TRUE /*ids*/ /*id*/ /*user_id*/ /*code*/ /*available*/ /*expired*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:ids, 'AND i.id = ANY(:ids::bigint[])')
    .optional(:id, 'AND i.id = :id')
    .optional(:user_id, 'AND i.user_id = :user_id')
    .optional(:code, 'AND i.code = :code')
    .optional(:available, 'AND (i.expires_at IS NULL OR i.expires_at >= :now)')
    .optional(:expired, 'AND i.expires_at IS NOT NULL AND i.expires_at < :now')
    .optional(:recent, order: 'ORDER BY i.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  ExistsCode = value 'SELECT 1 AS one FROM invites WHERE code = :code LIMIT 1'
  Insert = one <<~SQL
    INSERT INTO invites (autofollow, code, comment, expires_at, max_uses, uses, created_at, updated_at, user_id)
    VALUES (:autofollow, :code, :comment, :expires_at, :max_uses, :uses, :created_at, :updated_at, :user_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO invites (id, autofollow, code, comment, expires_at, max_uses, uses, created_at, updated_at, user_id)
    VALUES (:id, :autofollow, :code, :comment, :expires_at, :max_uses, :uses, :created_at, :updated_at, :user_id)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE invites SET autofollow = :autofollow, code = :code, comment = :comment, expires_at = :expires_at,
      max_uses = :max_uses, uses = :uses, updated_at = :updated_at, user_id = :user_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  IncrementUses = value 'UPDATE invites SET uses = uses + 1 WHERE id = :id RETURNING uses'
  DeleteUnused = exec 'DELETE FROM invites WHERE user_id = :user_id AND uses = 0'
  Delete = exec 'DELETE FROM invites WHERE id = :id'
end
