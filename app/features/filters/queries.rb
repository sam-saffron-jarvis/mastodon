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
  end
end
