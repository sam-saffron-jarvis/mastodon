# frozen_string_literal: true

module UserRoleQueries
  extend Qsql::Queries

  Count = value 'SELECT count(*) FROM user_roles'
  Find = one 'SELECT to_jsonb(r) AS attributes FROM user_roles r WHERE r.id = :id LIMIT 1'
  FindByName = one 'SELECT to_jsonb(r) AS attributes FROM user_roles r WHERE r.name = :name LIMIT 1'
  All = many 'SELECT to_jsonb(r) AS attributes FROM user_roles r'
  ByDescendingPosition = many 'SELECT to_jsonb(r) AS attributes FROM user_roles r ORDER BY r.position DESC, r.id ASC'
  Assignable = many 'SELECT to_jsonb(r) AS attributes FROM user_roles r WHERE r.id <> :everyone_id ORDER BY r.position ASC, r.id ASC'
  WithAnyPermission = many 'SELECT to_jsonb(r) AS attributes FROM user_roles r WHERE (r.permissions & :mask) <> 0'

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
