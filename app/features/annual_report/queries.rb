# frozen_string_literal: true

class AnnualReport
  module Queries
    extend Qsql::Queries

    fragment :year_statuses, <<~SQL
      s.account_id = :account_id AND s.id BETWEEN :first_id AND :last_id AND s.deleted_at IS NULL
    SQL

    StatusCounts = one <<~SQL
      SELECT count(*) AS total,
             count(*) FILTER (WHERE s.reblog_of_id IS NULL AND (NOT s.reply OR s.in_reply_to_account_id = s.account_id)) AS standalone,
             count(*) FILTER (WHERE s.in_reply_to_id IS NOT NULL AND s.in_reply_to_account_id <> s.account_id) AS replies,
             count(*) FILTER (WHERE s.reblog_of_id IS NOT NULL) AS reblogs,
             count(*) FILTER (WHERE s.poll_id IS NOT NULL) AS polls
      FROM statuses s
      WHERE {year_statuses}
    SQL

    FollowerCount = value <<~SQL
      SELECT count(*) FROM follows
      WHERE target_account_id = :account_id AND created_at >= :starts_at AND created_at < :ends_at
    SQL

    DistributableStatus = value <<~SQL
      SELECT 1 AS present FROM statuses s WHERE {year_statuses} AND s.visibility IN (0, 1) LIMIT 1
    SQL

    MostRebloggedStatus = value <<~SQL
      SELECT s.id
      FROM statuses s JOIN status_stats stats ON stats.status_id = s.id
      WHERE {year_statuses} AND s.visibility IN (0, 1)
      ORDER BY stats.reblogs_count DESC, s.id ASC LIMIT 1
    SQL

    TaggedStatus = value <<~SQL
      SELECT 1 AS present FROM statuses s JOIN statuses_tags st ON st.status_id = s.id
      WHERE {year_statuses} LIMIT 1
    SQL

    TopHashtags = many <<~SQL
      SELECT coalesce(t.display_name, t.name) AS name, count(*) AS count
      FROM statuses s JOIN statuses_tags st ON st.status_id = s.id JOIN tags t ON t.id = st.tag_id
      WHERE {year_statuses}
      GROUP BY coalesce(t.display_name, t.name)
      HAVING count(*) > :minimum_taggings
      ORDER BY count(*) DESC, coalesce(t.display_name, t.name) ASC
      LIMIT :limit
    SQL
  end
end
