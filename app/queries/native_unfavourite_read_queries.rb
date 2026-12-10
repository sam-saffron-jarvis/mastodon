# frozen_string_literal: true

module NativeUnfavouriteReadQueries
  extend Qsql::Queries

  KeptStatus = one 'SELECT * FROM statuses WHERE id = :id AND deleted_at IS NULL ORDER BY id DESC LIMIT 1'
end
