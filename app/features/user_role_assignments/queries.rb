# frozen_string_literal: true

module UserRoleAssignments
  module Queries
    extend Qsql::Queries

    Counts = many(<<~SQL).index_by(:role_id).skip_if_empty(:role_ids)
      SELECT role_id, count(*) AS user_count FROM users WHERE role_id = ANY(:role_ids::bigint[])
      GROUP BY role_id
    SQL
  end
end
