# frozen_string_literal: true

module WelcomeMail
  module Queries
    extend Qsql::Queries

    # Match the old default status order and visibility restrictions, with the
    # limit applied separately to each tag before fetching its account payloads.
    RecentPublicAuthors = many(<<~SQL).group_by(:tag_id).skip_if_empty(:tag_ids)
      SELECT wanted.tag_id, to_jsonb(a) - 'private_key' AS account_attributes
      FROM unnest(:tag_ids::bigint[]) AS wanted(tag_id)
      CROSS JOIN LATERAL (
        SELECT s.id, s.account_id
        FROM statuses_tags st
        JOIN statuses s ON s.id = st.status_id
        JOIN accounts author ON author.id = s.account_id
        WHERE st.tag_id = wanted.tag_id AND s.deleted_at IS NULL AND s.visibility = 0
          AND author.suspended_at IS NULL AND author.silenced_at IS NULL AND author.requested_deletion_at IS NULL
        ORDER BY s.id DESC
        LIMIT 3
      ) recent
      JOIN accounts a ON a.id = recent.account_id
      ORDER BY wanted.tag_id, recent.id DESC
    SQL
  end
end
