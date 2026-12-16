# frozen_string_literal: true

module UserSecurity::Queries
  extend Qsql::Queries

  LockUser = one 'SELECT id FROM users WHERE id = :id FOR NO KEY UPDATE'
end
