# frozen_string_literal: true

module Filters
  module Queries
    extend Qsql::Queries

    SettingsSummaries = many <<~SQL
      SELECT f.id, f.phrase AS title, f.expires_at, f.context,
        (SELECT count(*) FROM custom_filter_keywords k WHERE k.custom_filter_id = f.id) AS keyword_count,
        ARRAY(SELECT k.keyword FROM custom_filter_keywords k WHERE k.custom_filter_id = f.id
              ORDER BY k.id LIMIT :preview_limit) AS keyword_preview,
        (SELECT count(*) FROM custom_filter_statuses s WHERE s.custom_filter_id = f.id) AS status_count
      FROM custom_filters f WHERE f.account_id = :account_id
      ORDER BY f.phrase
    SQL

    SettingsStatusPage = many <<~SQL
      SELECT f.id AS filter_id, f.phrase AS title,
             (SELECT count(*) FROM custom_filter_statuses WHERE custom_filter_id = f.id) AS total_count,
             rules.id AS rule_id, to_jsonb(s) AS status_attributes
      FROM custom_filters f
      LEFT JOIN LATERAL (
        SELECT id, status_id FROM custom_filter_statuses
        WHERE custom_filter_id = f.id
        ORDER BY id LIMIT :limit OFFSET :offset
      ) rules ON TRUE
      LEFT JOIN statuses s ON s.id = rules.status_id AND s.deleted_at IS NULL
      WHERE f.id = :id AND f.account_id = :account_id
      ORDER BY rules.id
    SQL

    ExportStatuses = many <<~SQL
      SELECT s.id, s.account_id, s.uri, s.local, s.reblog_of_id,
             jsonb_build_object('id', a.id, 'username', a.username, 'id_scheme', a.id_scheme) AS export_author
      FROM statuses s
      LEFT JOIN accounts a ON a.id = s.account_id AND (s.local OR s.uri IS NULL)
      WHERE s.deleted_at IS NULL AND s.id = ANY(:ids::bigint[])
        AND EXISTS (SELECT 1 FROM custom_filter_statuses r
                    JOIN custom_filters f ON f.id = r.custom_filter_id
                    WHERE r.status_id = s.id AND f.account_id = :account_id)
    SQL
  end
end
