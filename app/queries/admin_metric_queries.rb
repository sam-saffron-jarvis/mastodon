# frozen_string_literal: true

module AdminMetricQueries
  extend Qsql::Queries

  DatabaseSize = value 'SELECT pg_database_size(current_database())'
  fragment :media_bytes, 'COALESCE(m.file_file_size, 0)::bigint + COALESCE(m.thumbnail_file_size, 0)'

  MediaSize = value <<~SQL
    SELECT (SELECT COALESCE(SUM({media_bytes}), 0) FROM media_attachments m)
         + (SELECT COALESCE(SUM(image_file_size), 0) FROM custom_emojis)
         + (SELECT COALESCE(SUM(image_file_size), 0) FROM preview_cards)
         + (SELECT COALESCE(SUM(COALESCE(avatar_file_size, 0)::bigint + COALESCE(header_file_size, 0)), 0) FROM accounts)
         + (SELECT COALESCE(SUM(dump_file_size), 0) FROM backups)
         + (SELECT COALESCE(SUM(file_file_size), 0) FROM site_uploads) AS bytes
  SQL

  fragment :domain, <<~SQL.squish
    (a.domain = :domain OR (:include_subdomains::boolean AND right(a.domain, length(:domain::text) + 1) = '.' || :domain::text))
  SQL
  fragment :axis, <<~SQL.squish
    generate_series(:start_at::date::timestamp, :end_at::date::timestamp, '1 day') AS d(day)
  SQL

  AccountsTotal = value <<~SQL
    SELECT COUNT(*) FROM accounts a
    WHERE {domain}
  SQL
  AccountsDaily = many <<~SQL
    SELECT d.day AS period, (
      SELECT COUNT(*) FROM accounts a
      WHERE {domain} AND a.created_at >= d.day AND a.created_at < d.day + interval '1 day'
    ) AS value FROM {axis} ORDER BY d.day
  SQL

  ReportsTotal = value <<~SQL
    SELECT COUNT(*) FROM reports r JOIN accounts a ON a.id = r.target_account_id
    WHERE {domain}
  SQL
  ReportsDaily = many <<~SQL
    SELECT d.day AS period, (
      SELECT COUNT(*) FROM reports r JOIN accounts a ON a.id = r.target_account_id
      WHERE {domain} AND r.created_at >= d.day AND r.created_at < d.day + interval '1 day'
    ) AS value FROM {axis} ORDER BY d.day
  SQL

  FollowsTotal = value <<~SQL
    SELECT COUNT(*) FROM follows f JOIN accounts a ON a.id = f.target_account_id
    WHERE {domain}
  SQL
  FollowsDaily = many <<~SQL
    SELECT d.day AS period, (
      SELECT COUNT(*) FROM follows f JOIN accounts a ON a.id = f.target_account_id
      WHERE {domain} AND f.created_at >= d.day AND f.created_at < d.day + interval '1 day'
    ) AS value FROM {axis} ORDER BY d.day
  SQL

  FollowersTotal = value <<~SQL
    SELECT COUNT(*) FROM follows f JOIN accounts a ON a.id = f.account_id
    WHERE {domain}
  SQL
  FollowersDaily = many <<~SQL
    SELECT d.day AS period, (
      SELECT COUNT(*) FROM follows f JOIN accounts a ON a.id = f.account_id
      WHERE {domain} AND f.created_at >= d.day AND f.created_at < d.day + interval '1 day'
    ) AS value FROM {axis} ORDER BY d.day
  SQL

  StatusesTotal = value <<~SQL
    SELECT COUNT(*) FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE {domain} AND s.deleted_at IS NULL
  SQL
  StatusesDaily = many <<~SQL
    SELECT d.day AS period, (
      SELECT COUNT(*) FROM statuses s JOIN accounts a ON a.id = s.account_id
      WHERE {domain} AND s.created_at >= d.day AND s.created_at < d.day + interval '1 day'
        AND s.id BETWEEN :earliest_status_id AND :latest_status_id
    ) AS value FROM {axis} ORDER BY d.day
  SQL

  MediaTotal = value <<~SQL
    SELECT COALESCE(SUM({media_bytes}), 0)::bigint AS bytes FROM media_attachments m JOIN accounts a ON a.id = m.account_id
    WHERE {domain}
  SQL
  MediaDaily = many <<~SQL
    SELECT d.day AS period, (
      SELECT COALESCE(SUM({media_bytes}), 0)::bigint FROM media_attachments m JOIN accounts a ON a.id = m.account_id
      WHERE {domain} AND m.id >= ((extract(epoch FROM d.day) * 1000)::bigint << 16)
        AND m.id < ((extract(epoch FROM d.day + interval '1 day') * 1000)::bigint << 16)
    ) AS value FROM {axis} ORDER BY d.day
  SQL
end
