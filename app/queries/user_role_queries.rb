# frozen_string_literal: true

module UserRoleQueries
  extend Qsql::Queries

  Count = value 'SELECT count(*) FROM user_roles'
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
    .optional(:by_position, order: 'ORDER BY r.position ASC, r.id ASC')
    .optional(:by_position_desc, order: 'ORDER BY r.position DESC, r.id ASC')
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
  SELECTED_COLUMNS = %i(collection_limit color highlighted name permissions position require_2fa).freeze
  UpdateAssignments = [*SELECTED_COLUMNS, :updated_at].map do |column|
    "#{column} = CASE WHEN '#{column}' = ANY(:changed::text[]) THEN :#{column} ELSE #{column} END"
  end.join(', ').freeze

  UpdateAll = one <<~SQL.squish
    UPDATE user_roles SET #{UpdateAssignments}
    WHERE id = :id RETURNING id, updated_at
  SQL

  EnsureEveryone = one <<~SQL.squish
    INSERT INTO user_roles (id, permissions, position, created_at, updated_at)
    VALUES (-99, :permissions, :position, :now, :now)
    ON CONFLICT (id) DO NOTHING
    RETURNING to_jsonb(user_roles) AS attributes
  SQL

  Delete = exec 'DELETE FROM user_roles WHERE id = :id'
end
