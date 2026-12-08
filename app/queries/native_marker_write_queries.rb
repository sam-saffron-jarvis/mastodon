# frozen_string_literal: true

module NativeMarkerWriteQueries
  extend Qsql::Queries

  OwnedMarker = one <<~SQL
    SELECT markers.*
    FROM markers
    WHERE user_id = :user_id AND timeline = :timeline
  SQL
end
