# frozen_string_literal: true

module UsernameBlockQueries
  extend Qsql::Queries

  COLUMNS = 'id, allow_with_approval, exact, normalized_username, username, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM username_blocks WHERE id = :id LIMIT 1"
  FindByUsername = one "SELECT #{COLUMNS} FROM username_blocks WHERE username = :username ORDER BY id ASC LIMIT 1"
  AlphabeticalPage = many "SELECT #{COLUMNS} FROM username_blocks ORDER BY username ASC, id ASC LIMIT :limit OFFSET :offset"
  ByIds = many "SELECT #{COLUMNS} FROM username_blocks WHERE id = ANY(:ids::bigint[]) ORDER BY id ASC"
  Count = value 'SELECT COUNT(*) FROM username_blocks'

  ExistsByUsername = value 'SELECT 1 AS one FROM username_blocks WHERE username = :username LIMIT 1'
  ExistsByUsernameExcept = value 'SELECT 1 AS one FROM username_blocks WHERE username = :username AND id <> :id LIMIT 1'

  MatchesExact = value <<~SQL
    SELECT 1 AS one FROM username_blocks
    WHERE exact = TRUE AND normalized_username = :normalized_username AND allow_with_approval = :allow_with_approval
    LIMIT 1
  SQL
  MatchesPartial = value <<~SQL
    SELECT 1 AS one FROM username_blocks
    WHERE exact = FALSE AND :normalized_username::varchar LIKE '%' || normalized_username || '%' AND allow_with_approval = :allow_with_approval
    LIMIT 1
  SQL

  Insert = one <<~SQL
    INSERT INTO username_blocks (allow_with_approval, exact, normalized_username, username, created_at, updated_at)
    VALUES (:allow_with_approval, :exact, :normalized_username, :username, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE username_blocks
    SET allow_with_approval = :allow_with_approval, exact = :exact, normalized_username = :normalized_username,
        username = :username, updated_at = :updated_at
    WHERE id = :id
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM username_blocks WHERE id = :id'
end
