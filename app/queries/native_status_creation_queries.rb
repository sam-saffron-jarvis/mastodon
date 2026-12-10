# frozen_string_literal: true

module NativeStatusCreationQueries
  extend Qsql::Queries

  # Only the requested kept row, before Status#proper or either quote policy check.
  RequestedQuoteStatus = one 'SELECT * FROM statuses WHERE id = :id AND deleted_at IS NULL'

  # StatusPolicy first reads the author through Status#account. Do not join it
  # to the requested status: the two stock reads can observe different commits.
  QuoteTargetAccount = value <<~SQL
    SELECT to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
                                                            'attribution_domains', a.attribution_domains::text) AS attributes
    FROM accounts a WHERE a.id = :id
  SQL

  # One directed check at its stock policy call site, not a batch of facts
  # for future predicates. The reader matches Rails' parameterized existence SQL.
  QuoteBlockingPair = tuples 'SELECT 1 AS one FROM "blocks" WHERE "blocks"."account_id" = :account_id AND "blocks"."target_account_id" = :target_account_id LIMIT :limit'

  # Match the existing after-commit update_column: use the committed primary
  # key, without touching updated_at or moving this write into the insert.
  StoreLocalUri = exec 'UPDATE statuses SET uri = :uri WHERE id = :id'

  fragment :plain_columns, <<~SQL
    account_id, application_id, conversation_id, created_at, deleted_at, edited_at, fetched_replies_at,
    language, local, ordered_media_attachment_ids, poll_id, quote_approval_policy, reblog_of_id, sensitive,
    spoiler_text, text, trendable, updated_at, uri, url, visibility, in_reply_to_account_id, in_reply_to_id, reply
  SQL

  fragment :plain_values, <<~SQL
    :account_id, :application_id, :conversation_id, :created_at, NULL, NULL, NULL,
    :language, TRUE, ARRAY[/*photo*/]::bigint[], NULL, :quote_approval_policy, NULL, :sensitive,
    :spoiler_text, :text, NULL, :updated_at, NULL, NULL, :visibility
  SQL

  fragment :plain_insert, 'INSERT INTO statuses ({plain_columns}) VALUES ({plain_values}, NULL, NULL, FALSE)'

  InsertPlainStatus = value '{plain_insert} RETURNING id'
  InsertStandalonePlainStatus = one '{plain_insert} RETURNING *'
  InsertStandalonePlainStatus.optional :photo, ':media_id::bigint'
  InsertStandalonePlainStatus.variant(:photo)

  InsertStandalonePlainReply = one <<~SQL
    INSERT INTO statuses ({plain_columns}) VALUES ({plain_values}, :in_reply_to_account_id, :in_reply_to_id, TRUE)
    RETURNING *
  SQL

  # Same predicates as PostStatusService's initial association read. Do not
  # lock the row or repeat these predicates at the later association update.
  FindUnattachedPhoto = one <<~SQL
    SELECT id, account_id, status_id, scheduled_status_id, created_at, updated_at, type, processing, remote_url, shortcode,
           description, blurhash, file_file_name, file_content_type, file_file_size, file_updated_at, file_storage_schema_version,
           file_meta::text AS file_meta, thumbnail_file_name, thumbnail_content_type, thumbnail_file_size, thumbnail_updated_at,
           thumbnail_remote_url, thumbnail_storage_schema_version
    FROM media_attachments
    WHERE id = :id AND account_id = :account_id AND status_id IS NULL
  SQL

  AttachPhoto = exec <<~SQL
    UPDATE media_attachments SET status_id = :status_id /*timestamp*/
    WHERE id = :id
  SQL
  AttachPhoto.optional :timestamp, ', updated_at = :updated_at'
  AttachPhoto.variant(:timestamp)

  InsertStandalonePoll = one <<~SQL
    INSERT INTO polls (
      account_id, status_id, created_at, updated_at, options, cached_tallies, expires_at,
      multiple, hide_totals, voters_count, votes_count
    ) VALUES (
      :account_id, :status_id, :created_at, :updated_at, :options::varchar[], :cached_tallies::bigint[], :expires_at,
      :multiple, :hide_totals, :voters_count, :votes_count
    ) RETURNING *
  SQL

  LinkStandalonePoll = exec 'UPDATE statuses SET poll_id = :poll_id WHERE id = :id'

  InsertRootConversation = value <<~SQL
    INSERT INTO conversations (created_at, parent_account_id, parent_status_id, updated_at, uri)
    VALUES (:created_at, NULL, NULL, :updated_at, NULL)
    RETURNING id
  SQL

  LinkRootConversation = exec <<~SQL
    UPDATE conversations
    SET parent_account_id = :parent_account_id, parent_status_id = :parent_status_id /*timestamp*/
    WHERE id = :id
  SQL
  LinkRootConversation.optional :timestamp, ', updated_at = :updated_at'
  LinkRootConversation.variant(:timestamp)

  # Use only for Rails' full local pending-row INSERT, never for acceptance.
  InsertPendingQuote = value <<~SQL
    INSERT INTO quotes (account_id, activity_uri, approval_uri, created_at, legacy,
                        quoted_account_id, quoted_status_id, state, status_id, updated_at)
    VALUES (:account_id, NULL, NULL, :created_at, FALSE, :quoted_account_id, :quoted_status_id, 0, :status_id, :updated_at)
    RETURNING id
  SQL

  # Keep the stock uniqueness probe independent of the INSERT. A competing
  # active mention must deny the silent one without being replaced.
  QuoteSilentMentionExists = tuples 'SELECT 1 AS one FROM "mentions" WHERE "mentions"."account_id" = :account_id AND "mentions"."status_id" = :status_id LIMIT :limit'

  InsertQuoteSilentMention = value <<~SQL
    INSERT INTO mentions (account_id, status_id, silent, created_at, updated_at)
    VALUES (:account_id, :status_id, TRUE, :created_at, :updated_at)
    RETURNING id
  SQL

  # Use the loaded primary key, like update!. Do not add a state predicate:
  # Rails observes the affected row count and owns its commit callbacks.
  AcceptPendingQuote = exec <<~SQL
    UPDATE quotes SET state = 1 /*updated_at*/ WHERE id = :id
  SQL
  AcceptPendingQuote.optional(:updated_at, ', updated_at = :updated_at')
  AcceptPendingQuote.variant(:updated_at)

  # Keep the first insert separate from the unlocked sampled-row update.
  # In particular an insert conflict must not become an upsert.
  InsertQuoteTargetStat = value <<~SQL
    INSERT INTO status_stats (
      status_id, replies_count, favourites_count, reblogs_count, quotes_count,
      untrusted_favourites_count, untrusted_reblogs_count, created_at, updated_at
    ) VALUES (
      :status_id, :replies_count, :favourites_count, :reblogs_count, :quotes_count,
      :untrusted_favourites_count, :untrusted_reblogs_count, :created_at, :updated_at
    ) RETURNING id
  SQL

  UpdateQuoteTargetStat = exec <<~SQL
    UPDATE status_stats SET quotes_count = :quotes_count /*updated_at*/ WHERE id = :id
  SQL
  UpdateQuoteTargetStat.optional(:updated_at, ', updated_at = :updated_at')
  UpdateQuoteTargetStat.variant(:updated_at)

  # A retry can point at an older or edited post. Only preload empty render
  # associations when the stored row and its current children establish that.
  OwnedPlainRetry = one <<~SQL
    SELECT to_jsonb(s) AS status, to_jsonb(c) AS conversation, to_jsonb(a) AS application
    FROM statuses s
    LEFT JOIN conversations c ON c.id = s.conversation_id
    LEFT JOIN oauth_applications a ON a.id = s.application_id
    WHERE s.id = :id AND s.account_id = :account_id AND s.deleted_at IS NULL
      AND s.local AND s.visibility = :visibility AND NOT s.reply
      AND s.in_reply_to_id IS NULL AND s.in_reply_to_account_id IS NULL AND s.reblog_of_id IS NULL
      AND s.spoiler_text = '' AND s.ordered_media_attachment_ids = ARRAY[]::bigint[] AND s.poll_id IS NULL
      AND NOT EXISTS (SELECT 1 FROM polls WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM quotes WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM mentions WHERE status_id = s.id AND NOT silent)
      AND NOT EXISTS (SELECT 1 FROM statuses_tags WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM tagged_objects WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM preview_cards_statuses WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM media_attachments WHERE status_id = s.id)
  SQL

  # Match the two branches of Status#increment_count!, not an atomic upsert.
  # The select is unlocked; an existing row is updated by its loaded primary key.
  ParentStatusStat = one 'SELECT * FROM status_stats WHERE status_id = :status_id LIMIT 1'

  InsertParentStatusStat = exec <<~SQL
    INSERT INTO status_stats (
      status_id, replies_count, favourites_count, reblogs_count, quotes_count,
      untrusted_favourites_count, untrusted_reblogs_count, created_at, updated_at
    ) VALUES (
      :status_id, :replies_count, :favourites_count, :reblogs_count, :quotes_count,
      :untrusted_favourites_count, :untrusted_reblogs_count, :now, :now
    )
  SQL

  UpdateParentStatusStat = exec <<~SQL
    UPDATE status_stats SET replies_count = :replies_count /*updated_at*/ /*untrusted_favourites_count*/ /*untrusted_reblogs_count*/
    WHERE id = :id
  SQL
  UpdateParentStatusStat.optional(:updated_at, ', updated_at = :updated_at')
    .optional(:untrusted_favourites_count, ', untrusted_favourites_count = :untrusted_favourites_count')
    .optional(:untrusted_reblogs_count, ', untrusted_reblogs_count = :untrusted_reblogs_count')

  ResponseConversationId = value 'SELECT id FROM conversations WHERE id = :id LIMIT 1'

  # On a new post these are usually absent, but the post and queued workers
  # are already visible. Preserve stock loading if anything has been added.
  ResponseSnapshot = one <<~SQL
    SELECT (SELECT to_jsonb(a) FROM account_stats a WHERE a.account_id = :account_id LIMIT 1) AS account_stat,
           (SELECT to_jsonb(s) FROM status_stats s WHERE s.status_id = :status_id LIMIT 1) AS status_stat,
           EXISTS (SELECT 1 FROM mentions WHERE status_id = :status_id AND NOT silent) AS active_mentions,
           EXISTS (SELECT 1 FROM tagged_objects WHERE status_id = :status_id) AS tagged_objects,
           EXISTS (SELECT 1 FROM preview_cards_statuses WHERE status_id = :status_id) AS preview_cards_status,
           EXISTS (SELECT 1 FROM media_attachments WHERE status_id = :status_id) AS media_attachments
  SQL

  DispatchChildren = one <<~SQL
    SELECT EXISTS (SELECT 1 FROM polls WHERE status_id = :status_id) AS poll,
           EXISTS (SELECT 1 FROM quotes WHERE status_id = :status_id) AS quote
  SQL

  RenderPoll = one 'SELECT * FROM polls WHERE id = :poll_id'
  RenderPollAccount = one 'SELECT domain FROM accounts WHERE id = :account_id'

  QuotePresent = value 'SELECT EXISTS (SELECT 1 FROM quotes WHERE status_id = :status_id)'

  PollPresent = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM polls WHERE status_id = :status_id)
  SQL

  QuoteReconciliationTags = many <<~SQL
    SELECT tags.* FROM tags INNER JOIN statuses_tags ON tags.id = statuses_tags.tag_id
    WHERE statuses_tags.status_id = :status_id
  SQL

  HasAttachedTags = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM statuses_tags WHERE status_id = :status_id)
  SQL

  IncrementAccountStatusCount = value <<~SQL
    INSERT INTO account_stats (account_id, statuses_count, last_status_at, created_at, updated_at)
    VALUES (:account_id, 1, :status_created_at, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT (account_id) DO UPDATE
    SET statuses_count = account_stats.statuses_count + 1,
        updated_at = CURRENT_TIMESTAMP,
        last_status_at = GREATEST(account_stats.last_status_at, EXCLUDED.last_status_at)
    RETURNING id
  SQL
end
