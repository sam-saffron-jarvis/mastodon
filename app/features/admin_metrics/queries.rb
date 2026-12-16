# frozen_string_literal: true

module AdminMetrics
  module Queries
    extend Qsql::Queries

    fragment :tagged_statuses, <<~SQL
      FROM statuses_tags st
      JOIN statuses s ON s.id = st.status_id
      JOIN accounts a ON a.id = s.account_id
      WHERE st.tag_id = :tag_id AND s.id BETWEEN :first_id AND :last_id
    SQL

    TagServersTotal = value <<~SQL
      SELECT COUNT(DISTINCT a.domain) {tagged_statuses}
      AND s.deleted_at IS NULL
    SQL

    # The daily series historically included discarded posts and counted the
    # local server (NULL domain) as one distinct server, unlike the total.
    TagServersDaily = many <<~SQL
      WITH domains_by_day AS (
        SELECT DISTINCT s.created_at::date AS day, a.domain {tagged_statuses}
      ), counts_by_day AS (
        SELECT day, COUNT(*) AS value FROM domains_by_day GROUP BY day
      )
      SELECT axis.day::date::timestamp AS period, COALESCE(counts.value, 0) AS value
      FROM generate_series(:start_at::timestamp, :end_at::timestamp, '1 day') AS axis(day)
      LEFT JOIN counts_by_day counts ON counts.day = axis.day::date
      ORDER BY axis.day
    SQL
  end
end
