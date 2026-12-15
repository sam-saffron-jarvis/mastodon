# frozen_string_literal: true

module AdminStatusQueries
  extend Qsql::Queries

  fragment :visible, <<~SQL.squish
    FROM statuses s
    WHERE s.account_id = :account_id AND s.deleted_at IS NULL AND s.visibility IN (0, 1)
      AND (NOT :media::boolean OR EXISTS (
        SELECT 1 FROM media_attachments m WHERE m.status_id = s.id AND m.account_id = s.account_id
      ))
  SQL

  Count = value 'SELECT count(*) {visible}'
  Page = many 'SELECT s.* {visible} ORDER BY s.id DESC LIMIT :limit OFFSET :offset'
end
