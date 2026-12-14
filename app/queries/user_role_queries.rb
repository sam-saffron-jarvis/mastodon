# frozen_string_literal: true

module UserRoleQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(r) AS attributes FROM user_roles r WHERE r.id = :id LIMIT 1'
  ByIds = many 'SELECT to_jsonb(r) AS attributes FROM user_roles r WHERE r.id = ANY(:ids::bigint[]) ORDER BY r.id ASC'
  Collection = many <<~SQL.squish
    SELECT to_jsonb(r) AS attributes FROM user_roles r
    WHERE TRUE /*ids*/ /*id*/ /*name*/ /*permissions_any*/ /*assignable*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:ids, 'AND r.id = ANY(:ids::bigint[])')
    .optional(:id, 'AND r.id = :id')
    .optional(:name, 'AND r.name = :name')
    .optional(:permissions_any, 'AND (r.permissions & :mask) <> 0')
    .optional(:assignable, 'AND r.id <> -99')
    .optional(:by_position, order: 'ORDER BY r.position ASC')
    .optional(:by_id, order: 'ORDER BY r.id ASC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Insert = one <<~SQL
    INSERT INTO user_roles (collection_limit, color, highlighted, name, permissions, position, require_2fa, created_at, updated_at)
    VALUES (:collection_limit, :color, :highlighted, :name, :permissions, :position, :require_2fa, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO user_roles (id, collection_limit, color, highlighted, name, permissions, position, require_2fa, created_at, updated_at)
    VALUES (:id, :collection_limit, :color, :highlighted, :name, :permissions, :position, :require_2fa, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE user_roles SET collection_limit = :collection_limit, color = :color, highlighted = :highlighted,
      name = :name, permissions = :permissions, position = :position, require_2fa = :require_2fa, updated_at = :updated_at
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM user_roles WHERE id = :id'
end
