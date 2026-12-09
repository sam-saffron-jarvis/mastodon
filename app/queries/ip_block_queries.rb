# frozen_string_literal: true

module IpBlockQueries
  extend Qsql::Queries

  Networks = column <<~SQL
    SELECT ip::text
    FROM ip_blocks
    WHERE severity = :severity
  SQL
end
