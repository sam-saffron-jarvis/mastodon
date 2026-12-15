# frozen_string_literal: true

module UserIpQueries
  extend Qsql::Queries

  ForUser = many <<~SQL
    SELECT to_jsonb(u) AS attributes FROM user_ips u WHERE u.user_id = :user_id
  SQL
  ForUsers = many <<~SQL
    SELECT to_jsonb(u) AS attributes FROM user_ips u WHERE u.user_id = ANY(:user_ids::bigint[])
  SQL
  RecentForUser = many <<~SQL
    SELECT to_jsonb(u) AS attributes FROM user_ips u WHERE u.user_id = :user_id ORDER BY u.used_at DESC
  SQL
  KnownNetwork = value <<~SQL
    SELECT 1 AS one FROM user_ips WHERE user_id = :user_id AND ip <<= :network::inet LIMIT 1
  SQL
  AllByMostRecentUse = many 'SELECT to_jsonb(u) AS attributes FROM user_ips u ORDER BY u.used_at DESC'
  InNetwork = many 'SELECT to_jsonb(u) AS attributes FROM user_ips u WHERE u.ip <<= :network::inet'
end
