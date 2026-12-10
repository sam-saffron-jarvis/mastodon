# frozen_string_literal: true

module NativeReblogWriteQueries
  extend Qsql::Queries

  # Deliberately omit id: the database default uses this Rails transaction's
  # timestamp and consumes the statuses sequence only for a selected row.
  InsertGuarded = value <<~SQL.squish
    INSERT INTO statuses (
      account_id, application_id, conversation_id, created_at, deleted_at, edited_at, fetched_replies_at,
      in_reply_to_account_id, in_reply_to_id, language, local, ordered_media_attachment_ids, poll_id,
      quote_approval_policy, reblog_of_id, reply, sensitive, spoiler_text, text, trendable, updated_at, uri, url, visibility
    )
    SELECT :account_id::bigint, NULL, :conversation_id::bigint, :created_at::timestamp, NULL, NULL, NULL,
           NULL, NULL, NULL, TRUE, NULL, NULL,
           0, :reblog_of_id::bigint, FALSE, FALSE, '', '', NULL, :updated_at::timestamp, NULL, NULL, :visibility::integer
    FROM statuses WHERE id = :reblog_of_id AND deleted_at IS NULL
    RETURNING id
  SQL
end
