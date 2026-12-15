# frozen_string_literal: true

module AccountProfiles
  module Queries
    extend Qsql::Queries

    RssStatuses = many(<<~SQL)
      SELECT s.* FROM statuses s
      WHERE s.account_id = :account_id AND s.deleted_at IS NULL
        AND s.visibility IN (0, 1) AND s.reblog_of_id IS NULL
        /*without_replies*/ /*only_media*/ /*tagged*/
      ORDER BY s.id DESC LIMIT :limit
    SQL
    RssStatuses
      .optional(:without_replies, 'AND (NOT s.reply OR s.in_reply_to_account_id = s.account_id)')
      .optional(:only_media, 'AND EXISTS (SELECT 1 FROM media_attachments m WHERE m.status_id = s.id AND m.account_id = s.account_id)')
      .optional(:tagged, 'AND EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = :tag_id)')
  end
end
