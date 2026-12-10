# frozen_string_literal: true

module NativeUnfollowQueries
  extend Qsql::Queries

  DeleteFollow = exec 'DELETE FROM "follows" WHERE "follows"."id" = :id'
end
