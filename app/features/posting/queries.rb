# frozen_string_literal: true

module Posting
  module Queries
    extend Qsql::Queries

    LockForDiscard = one 'SELECT deleted_at, reblog_of_id FROM statuses WHERE id = :id FOR UPDATE'
    MarkDiscarded = exec 'UPDATE statuses SET deleted_at = :now, updated_at = :now WHERE id = :id'
    CascadeToBoosts = exec <<~SQL
      UPDATE statuses SET deleted_at = :now
      WHERE reblog_of_id = :id AND (deleted_at IS NULL OR deleted_at = :old_deleted_at)
    SQL

    DeleteStatus = exec 'DELETE FROM statuses WHERE id = :id'

    DecrementAuthorStatusCount = one <<~SQL
      UPDATE account_stats SET statuses_count = GREATEST(statuses_count - 1, 0), updated_at = CURRENT_TIMESTAMP
      WHERE account_id = :account_id
      RETURNING *
    SQL

    SetRemoteStatusCounts = one <<~SQL
      INSERT INTO status_stats (status_id, untrusted_favourites_count, untrusted_reblogs_count, created_at, updated_at)
      VALUES (:status_id, :likes, :shares, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
      ON CONFLICT (status_id) DO UPDATE SET
        untrusted_favourites_count = COALESCE(EXCLUDED.untrusted_favourites_count, status_stats.untrusted_favourites_count),
        untrusted_reblogs_count = COALESCE(EXCLUDED.untrusted_reblogs_count, status_stats.untrusted_reblogs_count),
        updated_at = CURRENT_TIMESTAMP
      RETURNING *
    SQL

    DecrementStatusStatCount = exec <<~SQL
      UPDATE status_stats SET
        replies_count = GREATEST(replies_count - :replies_delta, 0),
        reblogs_count = GREATEST(reblogs_count - :reblogs_delta, 0),
        untrusted_reblogs_count = CASE WHEN :reblogs_delta <> 0 AND untrusted_reblogs_count IS NOT NULL
          THEN LEAST(GREATEST(GREATEST(untrusted_reblogs_count, 0) - :reblogs_delta, 0), 100000000)
          ELSE untrusted_reblogs_count END,
        updated_at = CURRENT_TIMESTAMP
      WHERE status_id = :status_id
    SQL

    IncrementStatusStatCount = exec <<~SQL
      INSERT INTO status_stats (status_id, replies_count, favourites_count, reblogs_count, quotes_count, created_at, updated_at)
      VALUES (:status_id, GREATEST(:replies_delta, 0), 0, GREATEST(:reblogs_delta, 0), 0, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
      ON CONFLICT (status_id) DO UPDATE
      SET replies_count = GREATEST(status_stats.replies_count + :replies_delta, 0),
          reblogs_count = GREATEST(status_stats.reblogs_count + :reblogs_delta, 0),
          untrusted_reblogs_count = CASE WHEN :reblogs_delta <> 0 AND status_stats.untrusted_reblogs_count IS NOT NULL
            THEN LEAST(GREATEST(GREATEST(status_stats.untrusted_reblogs_count, 0) + :reblogs_delta, 0), 100000000)
            ELSE status_stats.untrusted_reblogs_count END,
          updated_at = CURRENT_TIMESTAMP
    SQL

    StoreUri = exec 'UPDATE statuses SET uri = :uri WHERE id = :id'

    fragment :kept_status_uri, <<~SQL
      FROM statuses s WHERE s.deleted_at IS NULL AND (s.uri = :uri /*alternate_url*/)
      /*author*/
    SQL

    KeptStatusIdByUri = value 'SELECT s.id {kept_status_uri} LIMIT 1'
    KeptStatusIdByUri.optional(:author, 'AND s.account_id = :account_id')

    KeptStatusByUri = one 'SELECT s.* {kept_status_uri} /*newest*/ LIMIT 1'
    KeptStatusByUri.optional(:author, 'AND s.account_id = :account_id')
      .optional(:newest, 'ORDER BY s.id DESC')
      .optional(:alternate_url, 'OR (s.uri = :alt_uri AND s.url = :alt_url)')

    KeptStatusIdsByUris = column <<~SQL
      SELECT s.id FROM statuses s WHERE s.uri = ANY(:uris::text[]) AND s.deleted_at IS NULL
      ORDER BY s.id DESC
    SQL

    HasEditHistory = value 'SELECT EXISTS (SELECT 1 FROM status_edits WHERE status_id = :status_id)'

    InsertStatus = one <<~SQL
      INSERT INTO statuses (
        account_id, application_id, conversation_id, created_at, deleted_at, edited_at,
        fetched_replies_at, language, local, ordered_media_attachment_ids, poll_id,
        quote_approval_policy, reblog_of_id, reply, sensitive, spoiler_text, text,
        trendable, updated_at, uri, url, visibility, in_reply_to_account_id, in_reply_to_id
      ) VALUES (
        :account_id, :application_id, :conversation_id, :created_at, :deleted_at, :edited_at,
        :fetched_replies_at, :language, :local, :ordered_media_attachment_ids::bigint[], :poll_id,
        :quote_approval_policy, :reblog_of_id, :reply, :sensitive, :spoiler_text, :text,
        :trendable, :updated_at, :uri, :url, :visibility, :in_reply_to_account_id, :in_reply_to_id
      ) RETURNING *
    SQL

    InsertStatusWithId = one <<~SQL
      INSERT INTO statuses (
        id, account_id, application_id, conversation_id, created_at, deleted_at, edited_at,
        fetched_replies_at, language, local, ordered_media_attachment_ids, poll_id,
        quote_approval_policy, reblog_of_id, reply, sensitive, spoiler_text, text,
        trendable, updated_at, uri, url, visibility, in_reply_to_account_id, in_reply_to_id
      ) VALUES (
        :id, :account_id, :application_id, :conversation_id, :created_at, :deleted_at, :edited_at,
        :fetched_replies_at, :language, :local, :ordered_media_attachment_ids::bigint[], :poll_id,
        :quote_approval_policy, :reblog_of_id, :reply, :sensitive, :spoiler_text, :text,
        :trendable, :updated_at, :uri, :url, :visibility, :in_reply_to_account_id, :in_reply_to_id
      ) /*ignore_id_collision*/ RETURNING *
    SQL
    InsertStatusWithId.optional(:ignore_id_collision, 'ON CONFLICT (id) DO NOTHING')

    UpdateStatus = one <<~SQL
      UPDATE statuses SET
        account_id = CASE WHEN 'account_id' = ANY(:columns::text[]) THEN :account_id ELSE account_id END,
        application_id = CASE WHEN 'application_id' = ANY(:columns::text[]) THEN :application_id ELSE application_id END,
        conversation_id = CASE WHEN 'conversation_id' = ANY(:columns::text[]) THEN :conversation_id ELSE conversation_id END,
        deleted_at = CASE WHEN 'deleted_at' = ANY(:columns::text[]) THEN :deleted_at ELSE deleted_at END,
        edited_at = CASE WHEN 'edited_at' = ANY(:columns::text[]) THEN :edited_at ELSE edited_at END,
        fetched_replies_at = CASE WHEN 'fetched_replies_at' = ANY(:columns::text[]) THEN :fetched_replies_at ELSE fetched_replies_at END,
        language = CASE WHEN 'language' = ANY(:columns::text[]) THEN :language ELSE language END,
        local = CASE WHEN 'local' = ANY(:columns::text[]) THEN :local ELSE local END,
        ordered_media_attachment_ids = CASE WHEN 'ordered_media_attachment_ids' = ANY(:columns::text[]) THEN :ordered_media_attachment_ids::bigint[] ELSE ordered_media_attachment_ids END,
        poll_id = CASE WHEN 'poll_id' = ANY(:columns::text[]) THEN :poll_id ELSE poll_id END,
        quote_approval_policy = CASE WHEN 'quote_approval_policy' = ANY(:columns::text[]) THEN :quote_approval_policy ELSE quote_approval_policy END,
        reblog_of_id = CASE WHEN 'reblog_of_id' = ANY(:columns::text[]) THEN :reblog_of_id ELSE reblog_of_id END,
        reply = CASE WHEN 'reply' = ANY(:columns::text[]) THEN :reply ELSE reply END,
        sensitive = CASE WHEN 'sensitive' = ANY(:columns::text[]) THEN :sensitive ELSE sensitive END,
        spoiler_text = CASE WHEN 'spoiler_text' = ANY(:columns::text[]) THEN :spoiler_text ELSE spoiler_text END,
        text = CASE WHEN 'text' = ANY(:columns::text[]) THEN :text ELSE text END,
        trendable = CASE WHEN 'trendable' = ANY(:columns::text[]) THEN :trendable ELSE trendable END,
        updated_at = CASE WHEN 'updated_at' = ANY(:columns::text[]) THEN :updated_at ELSE updated_at END,
        uri = CASE WHEN 'uri' = ANY(:columns::text[]) THEN :uri ELSE uri END,
        url = CASE WHEN 'url' = ANY(:columns::text[]) THEN :url ELSE url END,
        visibility = CASE WHEN 'visibility' = ANY(:columns::text[]) THEN :visibility ELSE visibility END,
        in_reply_to_account_id = CASE WHEN 'in_reply_to_account_id' = ANY(:columns::text[]) THEN :in_reply_to_account_id ELSE in_reply_to_account_id END,
        in_reply_to_id = CASE WHEN 'in_reply_to_id' = ANY(:columns::text[]) THEN :in_reply_to_id ELSE in_reply_to_id END
      WHERE id = :id
      RETURNING *
    SQL
  end
end
