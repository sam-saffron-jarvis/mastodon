# frozen_string_literal: true

# Named statements for the plain Status graph value records. Reads select the
# row as-is; write statements list every column explicitly.
module StatusGraphQueries
  extend Qsql::Queries

  FindStatus = one <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.id = :id AND s.deleted_at IS NULL
  SQL

  FindStatusAny = one <<~SQL
    SELECT s.* FROM statuses s WHERE s.id = :id
  SQL

  FindStatuses = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.* FROM statuses s
    WHERE s.id = ANY(:ids::bigint[]) AND s.deleted_at IS NULL
  SQL

  FindStatusesAny = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.* FROM statuses s WHERE s.id = ANY(:ids::bigint[])
  SQL

  # Explicit one-shot condition shapes. These keep their predicates in SQL,
  # never as an ActiveRecord relation or dynamic SQL builder.
  StatusesByIds = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.* FROM statuses s
    WHERE s.id = ANY(:ids::bigint[]) AND s.deleted_at IS NULL
    ORDER BY s.id DESC
  SQL

  StatusesByAccount = many <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.account_id = :account_id AND s.deleted_at IS NULL
    ORDER BY s.id DESC LIMIT :limit
  SQL

  CountStatuses = value 'SELECT COUNT(*) FROM statuses WHERE deleted_at IS NULL'
  CountAccountStatuses = value 'SELECT COUNT(*) FROM statuses WHERE account_id = :account_id /*kept*/'
  CountAccountStatuses.optional(:kept, 'AND deleted_at IS NULL')
  CountConversations = value 'SELECT COUNT(*) FROM conversations'
  CountPolls = value 'SELECT COUNT(*) FROM polls'
  ExpiredPolls = many 'SELECT * FROM polls WHERE expires_at IS NOT NULL AND expires_at < CURRENT_TIMESTAMP ORDER BY id'
  FirstCollection = one 'SELECT * FROM collections ORDER BY id ASC LIMIT 1'
  LastCollection = one 'SELECT * FROM collections ORDER BY id DESC LIMIT 1'
  CountQuotes = value 'SELECT COUNT(*) FROM quotes'
  CountMentions = value 'SELECT COUNT(*) FROM mentions'
  CountMediaAttachments = value 'SELECT COUNT(*) FROM media_attachments'
  CountStatusPins = value 'SELECT COUNT(*) FROM status_pins'
  CountStatusEdits = value 'SELECT COUNT(*) FROM status_edits'
  CountCollections = value 'SELECT COUNT(*) FROM collections'
  CountCollectionItems = value 'SELECT COUNT(*) FROM collection_items'
  CountPreviewCards = value 'SELECT COUNT(*) FROM preview_cards'
  CountTaggedObjects = value 'SELECT COUNT(*) FROM tagged_objects'
  CountStatusStats = value 'SELECT COUNT(*) FROM status_stats'
  CountAccountConversations = value 'SELECT COUNT(*) FROM account_conversations'
  CountCustomEmojis = value 'SELECT COUNT(*) FROM custom_emojis'
  CountTags = value 'SELECT COUNT(*) FROM tags'
  TagReviewed = many 'SELECT * FROM tags WHERE reviewed_at IS NOT NULL ORDER BY id DESC'
  TagUnreviewed = many 'SELECT * FROM tags WHERE reviewed_at IS NULL ORDER BY id DESC'
  TagMatchesName = many 'SELECT * FROM tags WHERE lower(name) LIKE lower(:pattern) ORDER BY id DESC'
  TagNotFeaturedBy = many 'SELECT * FROM tags WHERE id NOT IN (SELECT tag_id FROM featured_tags WHERE account_id = :account_id) ORDER BY id DESC'
  TagRecentlyUsed = many <<~SQL
    SELECT tags.* FROM tags
    JOIN statuses_tags ON statuses_tags.tag_id = tags.id
    JOIN statuses ON statuses.id = statuses_tags.status_id
    WHERE statuses.id IN (
      SELECT id FROM statuses WHERE account_id = :account_id AND deleted_at IS NULL AND id >= :min_id
      ORDER BY id DESC LIMIT :limit
    )
    GROUP BY tags.id
    ORDER BY COUNT(statuses.id) DESC, tags.id DESC
  SQL

  TagSuggestionsForAccount = many <<~SQL
    SELECT tags.* FROM tags
    JOIN statuses_tags ON statuses_tags.tag_id = tags.id
    WHERE statuses_tags.status_id IN (
      SELECT id FROM statuses WHERE account_id = :account_id AND deleted_at IS NULL AND id >= :min_id
      ORDER BY id DESC LIMIT :scan_limit
    )
      AND NOT EXISTS (SELECT 1 FROM featured_tags WHERE account_id = :account_id AND tag_id = tags.id)
    GROUP BY tags.id
    HAVING COUNT(*) > 1
    ORDER BY COUNT(*) DESC, tags.id DESC
    LIMIT :limit
  SQL

  StatusScoped = many <<~SQL
    SELECT s.* FROM statuses s
    WHERE TRUE /*kept*/ /*discarded*/
      /*reblog_only*/ /*poll_only*/ /*no_polls*/ /*without_replies*/ /*not_reply*/
      /*without_reblogs*/ /*reply_to_account*/ /*not_replying_to*/ /*remote*/ /*local*/
      /*tagged_any*/ /*tagged_all*/ /*tagged_none*/ /*excluded_accounts*/ /*excluded_domains*/
      /*without_empty_attachments*/ /*uri*/ /*text*/ /*language*/ /*visibility*/ /*in_reply_to_id*/
      /*reblog_of_id*/ /*account_page*/ /*account_ids*/ /*ids*/
      /*fetch_replies*/ /*do_not_fetch_replies*/ /*unsubscribed*/
      /*created_from*/ /*created_before*/ /*created_through*/ /*batch_before*/ /*none*/
    ORDER BY s.id DESC /*limit*/
  SQL
  StatusScoped.optional(:kept, 'AND s.deleted_at IS NULL')
    .optional(:discarded, 'AND s.deleted_at IS NOT NULL')
    .optional(:reblog_only, 'AND s.reblog_of_id IS NOT NULL')
    .optional(:poll_only, 'AND s.poll_id IS NOT NULL')
    .optional(:no_polls, 'AND s.poll_id IS NULL')
    .optional(:without_replies, 'AND (s.reply = FALSE OR s.in_reply_to_account_id = s.account_id)')
    .optional(:not_reply, 'AND s.reply = FALSE')
    .optional(:without_reblogs, 'AND s.reblog_of_id IS NULL')
    .optional(:reply_to_account, 'AND s.in_reply_to_account_id = s.account_id')
    .optional(:not_replying_to, 'AND s.in_reply_to_account_id IS NOT NULL AND s.in_reply_to_account_id <> :account_id')
    .optional(:remote, 'AND s.local = FALSE AND s.uri IS NOT NULL')
    .optional(:local, 'AND (s.local = TRUE OR s.uri IS NULL)')
    .optional(:tagged_any, 'AND EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:tag_ids::bigint[]))')
    .optional(:tagged_all, 'AND (SELECT COUNT(DISTINCT st.tag_id) FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:tag_ids::bigint[])) = :tag_count')
    .optional(:tagged_none, 'AND NOT EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:tag_ids::bigint[]))')
    .optional(:excluded_accounts, 'AND NOT (s.account_id = ANY(:excluded_account_ids::bigint[]))')
    .optional(:excluded_domains, 'AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = s.account_id AND (a.domain IS NULL OR NOT (a.domain = ANY(:excluded_domains::text[]))))')
    .optional(:without_empty_attachments, 'AND (s.ordered_media_attachment_ids IS NULL OR s.ordered_media_attachment_ids <> \'{}\'::bigint[])')
    .optional(:uri, 'AND s.uri = ANY(:uris::text[])')
    .optional(:text, 'AND s.text = :text')
    .optional(:language, 'AND s.language = ANY(:languages::text[])')
    .optional(:visibility, 'AND s.visibility = ANY(:visibilities::int[])')
    .optional(:in_reply_to_id, 'AND s.in_reply_to_id = :in_reply_to_id')
    .optional(:reblog_of_id, 'AND s.reblog_of_id = ANY(:reblog_of_id::bigint[])')
    .optional(:account_page, 'AND s.account_id = :account_id')
    .optional(:account_ids, 'AND s.account_id = ANY(:account_ids::bigint[])')
    .optional(:ids, 'AND s.id = ANY(:ids::bigint[])')
    .optional(:fetch_replies, "AND (#{ActivityPubReplyFilterQueries::ELIGIBLE})")
    .optional(:do_not_fetch_replies, "AND NOT (#{ActivityPubReplyFilterQueries::ELIGIBLE})")
    .optional(:unsubscribed, "AND (#{ActivityPubReplyFilterQueries::UNSUBSCRIBED})")
    .optional(:created_from, 'AND s.created_at >= :created_from')
    .optional(:created_before, 'AND s.created_at < :created_before')
    .optional(:created_through, 'AND s.created_at <= :created_through')
    .optional(:batch_before, 'AND s.id < :batch_before_id')
    .optional(:none, 'AND FALSE')
    .optional(:limit, 'LIMIT :limit')

  StatusHasWarning = value <<~SQL
    SELECT EXISTS (
      SELECT 1 FROM account_warnings
      WHERE target_account_id = :account_id AND :status_id = ANY(status_ids)
    )
  SQL
  AccountStatusesInIdRange = many <<~SQL
    SELECT * FROM statuses
    WHERE account_id = :account_id AND id BETWEEN :since_id AND :max_id AND deleted_at IS NULL
    ORDER BY id DESC
  SQL
  StatusesByAccountIncludingDiscarded = many <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.account_id = :account_id
    ORDER BY s.id DESC LIMIT :limit
  SQL

  AccountFeedStatuses = many <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.account_id = :account_id AND s.deleted_at IS NULL
      /*visibilities*/ /*reblog_only*/ /*reblog_none*/ /*before_id*/ /*after_id*/
    ORDER BY s.id DESC LIMIT :limit
  SQL
  AccountFeedStatuses.optional(:visibilities, 'AND s.visibility = ANY(:visibilities::int[])')
    .optional(:reblog_none, 'AND s.reblog_of_id IS NULL')
    .optional(:reblog_only, 'AND s.reblog_of_id IS NOT NULL')
    .optional(:before_id, 'AND s.id < :before_id')
    .optional(:after_id, 'AND s.id > :after_id')


  fragment :account_status_filter, <<~SQL.squish
    FROM statuses s
    WHERE s.account_id = :account_id
      /*kept*/ /*visibilities*/
      /*visibility_public_or_private_mentioned*/ /*visibility_list_or_mentioned*/
      /*visibility_distributable_or_mentioned*/ /*visibility_mentioned*/
      /*reblog_filter*/ /*pinned*/ /*media*/ /*no_replies*/ /*no_reblogs*/ /*tagged*/
  SQL

  AccountStatuses = many 'SELECT s.* {account_status_filter} ORDER BY s.id DESC'
  ReportableAccountStatusIds = column <<~SQL
    SELECT s.id {account_status_filter} AND s.id = ANY(:ids::bigint[])
    ORDER BY s.id DESC
  SQL
  [AccountStatuses, ReportableAccountStatusIds].each do |query|
    query.optional(:kept, 'AND s.deleted_at IS NULL')
      .optional(:visibilities, 'AND s.visibility = ANY(:visibilities::int[])')
      .optional(:visibility_public_or_private_mentioned, 'AND (s.visibility IN (0,1) OR (s.visibility = 2 AND EXISTS (SELECT 1 FROM mentions m WHERE m.status_id = s.id AND m.account_id = :viewer_id )))')
      .optional(:visibility_list_or_mentioned, 'AND (s.visibility IN (0,1,2) OR EXISTS (SELECT 1 FROM mentions m WHERE m.status_id = s.id AND m.account_id = :viewer_id))')
      .optional(:visibility_distributable_or_mentioned, 'AND (s.visibility IN (0,1) OR EXISTS (SELECT 1 FROM mentions m WHERE m.status_id = s.id AND m.account_id = :viewer_id))')
      .optional(:visibility_mentioned, 'AND EXISTS (SELECT 1 FROM mentions m WHERE m.status_id = s.id AND m.account_id = :viewer_id)')
      .optional(:reblog_filter, 'AND (s.reblog_of_id IS NULL OR EXISTS (SELECT 1 FROM statuses rs JOIN accounts ra ON ra.id = rs.account_id WHERE rs.id = s.reblog_of_id AND (ra.domain IS NULL OR NOT (ra.domain = ANY(:excluded_domains::text[]))) AND NOT (ra.id = ANY(:excluded_account_ids::bigint[]))))')
      .optional(:pinned, 'AND EXISTS (SELECT 1 FROM status_pins p WHERE p.account_id = :account_id AND p.status_id = s.id)')
      .optional(:media, 'AND (s.ordered_media_attachment_ids IS NULL OR s.ordered_media_attachment_ids <> \'{}\'::bigint[]) AND EXISTS (SELECT 1 FROM media_attachments ma WHERE ma.status_id = s.id AND ma.account_id = :account_id)')
      .optional(:no_replies, 'AND (s.reply = FALSE OR s.in_reply_to_account_id = s.account_id)')
      .optional(:no_reblogs, 'AND s.reblog_of_id IS NULL')
      .optional(:tagged, 'AND EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = :tag_id)')
  end

  StatusesByIdsAndAccount = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.* FROM statuses s
    WHERE s.id = ANY(:ids::bigint[]) AND s.account_id = :account_id AND s.deleted_at IS NULL
  SQL

  ActiveMentionsForStatusIds = many(<<~SQL).skip_if_empty(:ids)
    SELECT status_id, account_id FROM mentions
    WHERE status_id = ANY(:ids::bigint[]) AND NOT silent ORDER BY id
  SQL

  ActiveMentionsByStatusesAndAccount = many(<<~SQL).skip_if_empty(:ids)
    SELECT m.status_id FROM mentions m
    WHERE m.status_id = ANY(:ids::bigint[]) AND m.account_id = :account_id AND NOT m.silent
  SQL

  TagFeedStatuses = many <<~SQL
    SELECT s.* FROM statuses s
    JOIN statuses_tags st ON st.status_id = s.id
    WHERE st.tag_id = :tag_id AND s.deleted_at IS NULL AND s.visibility = 0
      AND (s.reply = FALSE OR s.in_reply_to_account_id = s.account_id)
      /*ids*/ /*exclude_account*/ /*exclude_following*/ /*exclude_tags*/
    ORDER BY s.id DESC LIMIT :limit
  SQL
  TagFeedStatuses.optional(:ids, 'AND s.id = ANY(:ids::bigint[])')
    .optional(:exclude_account, 'AND s.account_id <> :exclude_account_id')
    .optional(:exclude_following, 'AND NOT EXISTS (SELECT 1 FROM follows f WHERE f.account_id = :viewer_id AND f.target_account_id = s.account_id)')
    .optional(:exclude_tags, 'AND NOT EXISTS (SELECT 1 FROM statuses_tags forbidden WHERE forbidden.status_id = s.id AND forbidden.tag_id = ANY(:forbidden_tag_ids::bigint[]))')

  StatusesByReblogOf = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.* FROM statuses s
    WHERE s.reblog_of_id = ANY(:ids::bigint[]) AND s.deleted_at IS NULL
  SQL

  StatusesByReblogOfWithDeletedAt = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.* FROM statuses s
    WHERE s.reblog_of_id = ANY(:ids::bigint[]) AND (s.deleted_at IS NULL OR s.deleted_at = :deleted_at)
  SQL

  SelfRepliesForStatus = many <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.account_id = :account_id AND s.in_reply_to_id = :status_id AND s.deleted_at IS NULL
      AND s.visibility IN (0, 1)
    ORDER BY s.id ASC LIMIT :limit
  SQL

  ReblogOfByAccount = many <<~SQL
    SELECT s.id, s.reblog_of_id FROM statuses s
    WHERE s.account_id = :account_id AND s.reblog_of_id = ANY(:ids::bigint[]) AND s.deleted_at IS NULL
  SQL

  PinnedStatusIds = many(<<~SQL).skip_if_empty(:ids)
    SELECT p.status_id FROM status_pins p
    WHERE p.account_id = :account_id AND p.status_id = ANY(:ids::bigint[])
  SQL

  FindStatusByUri = one <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.uri = :uri AND s.deleted_at IS NULL
    LIMIT 1
  SQL

  ReblogExists = value <<~SQL
    SELECT EXISTS (
      SELECT 1 FROM statuses s
      WHERE s.account_id = :account_id AND s.reblog_of_id = :reblog_of_id
        AND s.id <> :exclude_id AND s.deleted_at IS NULL
    )
  SQL

  AncestorIds = column <<~SQL
    WITH RECURSIVE search_tree(id, in_reply_to_id, path) AS (
      SELECT id, in_reply_to_id, ARRAY[id] FROM statuses WHERE id = :id
      UNION ALL
      SELECT statuses.id, statuses.in_reply_to_id, path || statuses.id
      FROM search_tree JOIN statuses ON statuses.id = search_tree.in_reply_to_id
      WHERE NOT statuses.id = ANY(path)
    )
    SELECT id FROM search_tree ORDER BY path LIMIT :limit
  SQL

  DescendantIds = column <<~SQL
    WITH RECURSIVE search_tree(id, path) AS (
      SELECT id, ARRAY[id] FROM statuses WHERE id = :id
      UNION ALL
      SELECT statuses.id, path || statuses.id
      FROM search_tree JOIN statuses ON statuses.in_reply_to_id = search_tree.id
      WHERE COALESCE(array_length(path, 1) < :depth, TRUE) AND NOT statuses.id = ANY(path)
    )
    SELECT id FROM search_tree ORDER BY path LIMIT :limit
  SQL

  ChewyPublicStatuses = many <<~SQL
    SELECT s.* FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE s.deleted_at IS NULL AND s.reblog_of_id IS NULL AND s.visibility = 0 AND a.indexable /*ids*/
    ORDER BY s.id ASC
  SQL
  ChewyPublicStatuses.optional(:ids, 'AND s.id = ANY(:ids::bigint[])')

  ChewyStatuses = many <<~SQL
    SELECT s.*,
           ARRAY(SELECT f.account_id FROM favourites f INNER JOIN accounts a ON a.id = f.account_id
                 WHERE f.status_id = s.id AND a.domain IS NULL) AS local_favouriter_ids,
           ARRAY(SELECT b.account_id FROM bookmarks b INNER JOIN accounts a ON a.id = b.account_id
                 WHERE b.status_id = s.id AND a.domain IS NULL) AS local_bookmarker_ids,
           ARRAY(SELECT a.id FROM accounts a INNER JOIN poll_votes v ON a.id = v.account_id
                 WHERE v.poll_id = s.poll_id AND a.domain IS NULL GROUP BY a.id) AS local_poll_voter_ids
    FROM statuses s
    WHERE s.deleted_at IS NULL AND s.reblog_of_id IS NULL /*ids*/
    ORDER BY s.id ASC
  SQL
  ChewyStatuses.optional(:ids, 'AND s.id = ANY(:ids::bigint[])')

  TagsListable = many 'SELECT * FROM tags WHERE listable IS NULL OR listable = TRUE ORDER BY id ASC'
  ChewyTagsBatch = many <<~SQL
    SELECT * FROM tags WHERE listable IS NOT FALSE /*after*/ ORDER BY id ASC LIMIT :limit
  SQL
  ChewyTagsBatch.optional(:after, 'AND id > :after_id')

  CountDirectMentionsInAncestors = value <<~SQL
    WITH RECURSIVE ancestors(id, in_reply_to_id, mention_id, path, depth) AS (
        SELECT s.id, s.in_reply_to_id, m.id, ARRAY[s.id], 0
        FROM statuses s
        LEFT JOIN mentions m ON m.silent = FALSE AND m.account_id = :sender_id AND m.status_id = s.id
        WHERE s.id = :id
      UNION ALL
        SELECT s.id, s.in_reply_to_id, m.id, ancestors.path || s.id, ancestors.depth + 1
        FROM ancestors
        JOIN statuses s ON s.id = ancestors.in_reply_to_id
        LEFT JOIN mentions m ON m.silent = FALSE AND m.account_id = :sender_id AND m.status_id = s.id AND s.account_id = :recipient_id
        WHERE ancestors.mention_id IS NULL AND NOT s.id = ANY(path) AND ancestors.depth < :depth_limit
    )
    SELECT COUNT(*)
    FROM ancestors
    JOIN statuses s ON s.id = ancestors.id
    WHERE ancestors.mention_id IS NOT NULL AND s.account_id = :recipient_id AND s.visibility = 3
  SQL




  PublicFeedStatuses = many <<~SQL
    SELECT s.* FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE s.deleted_at IS NULL AND s.visibility IN (0,1)
      AND a.suspended_at IS NULL AND a.silenced_at IS NULL AND a.requested_deletion_at IS NULL
      /*without_replies*/ /*without_reblogs*/ /*local*/ /*remote*/
      /*exclude_accounts*/ /*exclude_domains*/ /*media*/ /*languages*/
      /*max_id*/ /*since_id*/ /*min_id*/ /*discoverable*/ /*preview_card*/
    ORDER BY CASE WHEN :ascending::boolean THEN s.id END ASC, CASE WHEN NOT :ascending::boolean THEN s.id END DESC
    LIMIT :limit
  SQL
  PublicFeedStatuses
    .optional(:without_replies, 'AND (s.reply = FALSE OR s.in_reply_to_account_id = s.account_id)')
    .optional(:without_reblogs, 'AND s.reblog_of_id IS NULL')
    .optional(:local, 'AND (s.local = TRUE OR s.uri IS NULL)')
    .optional(:remote, 'AND (s.local = FALSE AND s.uri IS NOT NULL)')
    .optional(:exclude_accounts, 'AND NOT (s.account_id = ANY(:excluded_account_ids::bigint[]))')
    .optional(:exclude_domains, 'AND (a.domain IS NULL OR NOT (a.domain = ANY(:excluded_domains::text[])))')
    .optional(:media, 'AND EXISTS (SELECT 1 FROM media_attachments ma WHERE ma.status_id = s.id)')
    .optional(:languages, 'AND s.language = ANY(:languages::text[])')
    .optional(:max_id, 'AND s.id < :max_id')
    .optional(:since_id, 'AND s.id > :since_id')
    .optional(:min_id, 'AND s.id > :min_id')
    .optional(:discoverable, 'AND a.discoverable = TRUE AND a.moved_to_account_id IS NULL AND a.requested_deletion_at IS NULL')
    .optional(:preview_card, 'AND EXISTS (SELECT 1 FROM preview_cards_statuses pcs WHERE pcs.status_id = s.id AND pcs.preview_card_id = :preview_card_id)')

  PublicTagFeedStatuses = many <<~SQL
    SELECT s.* FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE s.deleted_at IS NULL AND s.visibility IN (0,1)
      AND a.suspended_at IS NULL AND a.silenced_at IS NULL AND a.requested_deletion_at IS NULL
      /*without_replies*/ /*without_reblogs*/ /*local*/ /*remote*/
      /*exclude_accounts*/ /*exclude_domains*/ /*media*/ /*languages*/
      /*any_tags*/ /*all_tags*/ /*none_tags*/ /*max_id*/ /*since_id*/ /*min_id*/
    ORDER BY CASE WHEN :ascending::boolean THEN s.id END ASC, CASE WHEN NOT :ascending::boolean THEN s.id END DESC
    LIMIT :limit
  SQL
  PublicTagFeedStatuses
    .optional(:without_replies, 'AND (s.reply = FALSE OR s.in_reply_to_account_id = s.account_id)')
    .optional(:without_reblogs, 'AND s.reblog_of_id IS NULL')
    .optional(:local, 'AND (s.local = TRUE OR s.uri IS NULL)')
    .optional(:remote, 'AND (s.local = FALSE AND s.uri IS NOT NULL)')
    .optional(:exclude_accounts, 'AND NOT (s.account_id = ANY(:excluded_account_ids::bigint[]))')
    .optional(:exclude_domains, 'AND (a.domain IS NULL OR NOT (a.domain = ANY(:excluded_domains::text[])))')
    .optional(:media, 'AND EXISTS (SELECT 1 FROM media_attachments ma WHERE ma.status_id = s.id)')
    .optional(:languages, 'AND s.language = ANY(:languages::text[])')
    .optional(:any_tags, 'AND EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:any_tag_ids::bigint[]))')
    .optional(:all_tags, 'AND NOT EXISTS (SELECT 1 FROM unnest(:all_tag_ids::bigint[]) AS t(tag_id) WHERE NOT EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = t.tag_id))')
    .optional(:none_tags, 'AND NOT EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:none_tag_ids::bigint[]))')
    .optional(:max_id, 'AND s.id < :max_id')
    .optional(:since_id, 'AND s.id > :since_id')
    .optional(:min_id, 'AND s.id > :min_id')

  FeedStatuses = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.* FROM statuses s
    WHERE s.deleted_at IS NULL AND s.id = ANY(:ids::bigint[])
      /*exclude_direct*/ /*exclude_reblogs*/ /*exclude_quotes*/ /*exclude_replies*/
    ORDER BY s.id DESC LIMIT :limit
  SQL
  FeedStatuses
    .optional(:exclude_direct, 'AND s.visibility <> 3')
    .optional(:exclude_reblogs, 'AND s.reblog_of_id IS NULL')
    .optional(:exclude_quotes, 'AND NOT EXISTS (SELECT 1 FROM quotes q WHERE q.status_id = s.id)')
    .optional(:exclude_replies, 'AND (s.in_reply_to_id IS NULL OR s.in_reply_to_id = :reply_to_id)')
  FeedStatusesAscending = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.* FROM statuses s
    WHERE s.deleted_at IS NULL AND s.id = ANY(:ids::bigint[])
      /*exclude_direct*/ /*exclude_reblogs*/ /*exclude_quotes*/ /*exclude_replies*/
    ORDER BY s.id ASC LIMIT :limit
  SQL
  FeedStatusesAscending
    .optional(:exclude_direct, 'AND s.visibility <> 3')
    .optional(:exclude_reblogs, 'AND s.reblog_of_id IS NULL')
    .optional(:exclude_quotes, 'AND NOT EXISTS (SELECT 1 FROM quotes q WHERE q.status_id = s.id)')
    .optional(:exclude_replies, 'AND (s.in_reply_to_id IS NULL OR s.in_reply_to_id = :reply_to_id)')

  ActivityPubReplies = many <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.in_reply_to_id = :status_id AND s.deleted_at IS NULL AND s.visibility IN (0,1)
      /*only_other*/ /*min_id*/
    ORDER BY s.id ASC LIMIT :limit
  SQL
  ActivityPubReplies.optional(:only_other, 'AND s.account_id <> :account_id AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = s.account_id AND a.suspended_at IS NULL)')
    .optional(:min_id, 'AND s.id > :min_id')

  QuotesForQuotedStatus = many 'SELECT * FROM quotes WHERE quoted_status_id = :quoted_status_id ORDER BY id'
  AcceptedQuotesForQuotedStatus = many 'SELECT * FROM quotes WHERE quoted_status_id = :quoted_status_id AND state = 1 ORDER BY id'
  QuoteByQuotedStatusAndStatus = one <<~SQL
    SELECT * FROM quotes WHERE quoted_status_id = :quoted_status_id AND status_id = :status_id /*accepted*/ LIMIT 1
  SQL
  QuoteByQuotedStatusAndStatus.optional(:accepted, 'AND state = 1')

  GrantQuotedAccountAccess = one <<~SQL
    INSERT INTO mentions (account_id, status_id, silent, created_at, updated_at)
    SELECT quoted_account_id, status_id, TRUE, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
    FROM quotes WHERE id = :quote_id AND quoted_account_id IS NOT NULL
    ON CONFLICT (account_id, status_id) DO NOTHING
    RETURNING *
  SQL
  QuoteAccountIdsForQuotedStatus = many 'SELECT account_id FROM quotes WHERE quoted_status_id = :quoted_status_id ORDER BY id'
  LocalQuoteAccountIdsForQuotedStatus = many <<~SQL
    SELECT q.account_id FROM quotes q JOIN accounts a ON a.id = q.account_id
    WHERE q.quoted_status_id = :quoted_status_id AND a.domain IS NULL ORDER BY q.id
  SQL
  QuotesAcceptedStatuses = many <<~SQL
    SELECT s.* FROM statuses s JOIN quotes q ON q.status_id = s.id
    WHERE q.quoted_status_id = :quoted_status_id AND q.state = 1 AND s.deleted_at IS NULL
      /*max_id*/ /*since_id*/
    ORDER BY s.id DESC LIMIT :limit
  SQL
  QuotesAcceptedStatuses.optional(:max_id, 'AND s.id < :max_id').optional(:since_id, 'AND s.id > :since_id')


  FavouritedByAccounts = many <<~SQL
    SELECT a.*, f.id AS favourite_cursor FROM accounts a JOIN favourites f ON f.account_id = a.id
    WHERE f.status_id = :status_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      /*exclude_accounts*/ /*exclude_domains*/ /*max_id*/ /*since_id*/
    ORDER BY f.id DESC LIMIT :limit
  SQL
  FavouritedByAccounts
    .optional(:exclude_accounts, 'AND NOT (a.id = ANY(:excluded_account_ids::bigint[]))')
    .optional(:exclude_domains, 'AND (a.domain IS NULL OR NOT (a.domain = ANY(:excluded_domains::text[])))')
    .optional(:max_id, 'AND f.id < :max_id')
    .optional(:since_id, 'AND f.id > :since_id')

  RebloggedByAccounts = many <<~SQL
    SELECT a.*, s.id AS reblog_cursor FROM accounts a JOIN statuses s ON s.account_id = a.id
    WHERE s.reblog_of_id = :status_id AND s.deleted_at IS NULL AND s.visibility IN (0,1) AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      /*exclude_accounts*/ /*exclude_domains*/ /*max_id*/ /*since_id*/
    ORDER BY s.id DESC LIMIT :limit
  SQL
  RebloggedByAccounts
    .optional(:exclude_accounts, 'AND NOT (a.id = ANY(:excluded_account_ids::bigint[]))')
    .optional(:exclude_domains, 'AND (a.domain IS NULL OR NOT (a.domain = ANY(:excluded_domains::text[])))')
    .optional(:max_id, 'AND s.id < :max_id')
    .optional(:since_id, 'AND s.id > :since_id')

  StatusesByInReplyTo = many 'SELECT * FROM statuses WHERE in_reply_to_id = :status_id AND deleted_at IS NULL ORDER BY id'
  RebloggerAccountIdsForStatus = many 'SELECT account_id FROM statuses WHERE reblog_of_id = :status_id AND deleted_at IS NULL ORDER BY id'
  LocalRebloggerAccountIdsForStatus = many <<~SQL
    SELECT s.account_id FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE s.reblog_of_id = :status_id AND s.deleted_at IS NULL AND a.domain IS NULL ORDER BY s.id
  SQL

  StatusByUriOrUrl = one <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.deleted_at IS NULL AND (s.uri = :uri /*or_alt*/)
    ORDER BY s.id DESC LIMIT 1
  SQL
  StatusByUriOrUrl.optional(:or_alt, 'OR (s.uri = :alt_uri AND s.url = :alt_url)')

  StatusesByUri = many(<<~SQL).skip_if_empty(:uris)
    SELECT s.* FROM statuses s
    WHERE s.uri = ANY(:uris::text[]) AND s.deleted_at IS NULL
    ORDER BY s.id DESC
  SQL

  StatusByAccountAndId = one <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.account_id = :account_id AND s.id = :id AND s.deleted_at IS NULL
    LIMIT 1
  SQL

  StatusByAccountAndReblog = one <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.account_id = :account_id AND s.reblog_of_id = :reblog_of_id AND s.deleted_at IS NULL
    ORDER BY s.id DESC LIMIT 1
  SQL

  StatusesByUriAndAccount = one <<~SQL
    SELECT s.* FROM statuses s
    WHERE s.uri = :uri AND s.account_id = :account_id AND s.deleted_at IS NULL
    LIMIT 1
  SQL

  LockKeptReblogTarget = one 'SELECT id FROM statuses WHERE id = :id AND deleted_at IS NULL FOR SHARE'
  LockStatus = one 'SELECT * FROM statuses WHERE id = :id FOR UPDATE'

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

  DeleteStatus = exec 'DELETE FROM statuses WHERE id = :id'

  PatchStatusesByIds = exec <<~SQL
    UPDATE statuses SET
      deleted_at = CASE WHEN 'deleted_at' = ANY(:columns::text[]) THEN :deleted_at ELSE deleted_at END,
      quote_approval_policy = CASE WHEN 'quote_approval_policy' = ANY(:columns::text[]) THEN :quote_approval_policy ELSE quote_approval_policy END,
      text = CASE WHEN 'text' = ANY(:columns::text[]) THEN :text ELSE text END,
      visibility = CASE WHEN 'visibility' = ANY(:columns::text[]) THEN :visibility ELSE visibility END
    WHERE id = ANY(:ids::bigint[]) AND (:include_discarded OR deleted_at IS NULL)
  SQL

  OldDiscardedStatusIds = column <<~SQL
    SELECT id FROM statuses WHERE deleted_at <= :cutoff /*after*/ ORDER BY id LIMIT :limit
  SQL
  OldDiscardedStatusIds.optional(:after, 'AND id > :after_id')

  DiscardStatus = exec <<~SQL
    UPDATE statuses SET deleted_at = :deleted_at /*updated_at*/ WHERE id = :id
  SQL
  DiscardStatus.optional :updated_at, ', updated_at = :updated_at'
  DiscardStatus.variant(:updated_at)

  DiscardReblogs = exec <<~SQL
    UPDATE statuses SET deleted_at = :deleted_at
    WHERE reblog_of_id = :id AND (deleted_at IS NULL OR deleted_at = :old_deleted_at)
  SQL

  UpdateStatusUri = exec 'UPDATE statuses SET uri = :uri WHERE id = :id'

  UpdateStatusPollId = exec 'UPDATE statuses SET poll_id = :poll_id WHERE id = :id'

  UpdateStatusConversation = exec 'UPDATE statuses SET conversation_id = :conversation_id WHERE id = :id'

  # Graph reads for concrete Status instances.
  MentionsByAccount = many <<~SQL
    SELECT m.* FROM mentions m WHERE m.account_id = :account_id ORDER BY m.id
  SQL

  PollsByAccount = many <<~SQL
    SELECT p.* FROM polls p WHERE p.account_id = :account_id ORDER BY p.id
  SQL

  StatusPinPair = one 'SELECT * FROM status_pins WHERE account_id = :account_id AND status_id = :status_id LIMIT 1'
  StatusPinByStatus = one 'SELECT * FROM status_pins WHERE status_id = :status_id LIMIT 1'
  StatusPinByAccount = one 'SELECT * FROM status_pins WHERE account_id = :account_id LIMIT 1'
  StatusPinsByAccount = many 'SELECT * FROM status_pins WHERE account_id = :account_id ORDER BY id'
  StatusPinIdsByAccount = many 'SELECT status_id FROM status_pins WHERE account_id = :account_id ORDER BY id'
  PinnedStatusesForAccount = many <<~SQL
    SELECT s.* FROM status_pins p JOIN statuses s ON s.id = p.status_id
    WHERE p.account_id = :account_id AND s.deleted_at IS NULL
    ORDER BY p.created_at DESC, p.id DESC
  SQL

  MentionsForStatus = many <<~SQL
    SELECT m.* FROM mentions m WHERE m.status_id = :status_id ORDER BY m.id
  SQL

  ActiveMentionsForStatus = many <<~SQL
    SELECT m.* FROM mentions m WHERE m.status_id = :status_id AND NOT m.silent ORDER BY m.id
  SQL

  MediaForStatus = many <<~SQL
    SELECT m.* FROM media_attachments m WHERE m.status_id = :status_id
  SQL

  TagsForStatus = many <<~SQL
    SELECT t.* FROM tags t JOIN statuses_tags st ON st.tag_id = t.id
    WHERE st.status_id = :status_id
  SQL

  TaggedObjectsForStatus = many <<~SQL
    SELECT t.id, t.ap_type, t.object_type, t.uri, t.status_id, t.created_at, t.updated_at,
           t.object_id AS tagged_object_id
    FROM tagged_objects t WHERE t.status_id = :status_id
  SQL

  StatusStatForStatus = one 'SELECT * FROM status_stats WHERE status_id = :status_id LIMIT 1'
  StatusStatById = one 'SELECT * FROM status_stats WHERE id = :id'
  InsertStatusStat = one <<~SQL
    INSERT INTO status_stats (
      status_id, replies_count, favourites_count, reblogs_count, quotes_count,
      untrusted_favourites_count, untrusted_reblogs_count, created_at, updated_at
    ) VALUES (
      :status_id, :replies_count, :favourites_count, :reblogs_count, :quotes_count,
      :untrusted_favourites_count, :untrusted_reblogs_count, :created_at, :updated_at
    ) RETURNING *
  SQL
  UpdateStatusStat = one <<~SQL
    UPDATE status_stats SET
      replies_count = CASE WHEN :write_replies_count THEN :replies_count ELSE replies_count END,
      favourites_count = CASE WHEN :write_favourites_count THEN :favourites_count ELSE favourites_count END,
      reblogs_count = CASE WHEN :write_reblogs_count THEN :reblogs_count ELSE reblogs_count END,
      quotes_count = CASE WHEN :write_quotes_count THEN :quotes_count ELSE quotes_count END,
      untrusted_favourites_count = CASE WHEN :write_untrusted_favourites_count THEN :untrusted_favourites_count ELSE untrusted_favourites_count END,
      untrusted_reblogs_count = CASE WHEN :write_untrusted_reblogs_count THEN :untrusted_reblogs_count ELSE untrusted_reblogs_count END,
      updated_at = CASE WHEN :write_updated_at THEN :updated_at ELSE updated_at END
    WHERE id = :id
    RETURNING *
  SQL
  DeleteStatusStat = exec 'DELETE FROM status_stats WHERE id = :id'

  SetRemoteStatusCounts = one <<~SQL
    INSERT INTO status_stats (status_id, untrusted_favourites_count, untrusted_reblogs_count, created_at, updated_at)
    VALUES (:status_id, :likes, :shares, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT (status_id) DO UPDATE SET
      untrusted_favourites_count = COALESCE(EXCLUDED.untrusted_favourites_count, status_stats.untrusted_favourites_count),
      untrusted_reblogs_count = COALESCE(EXCLUDED.untrusted_reblogs_count, status_stats.untrusted_reblogs_count),
      updated_at = CURRENT_TIMESTAMP
    RETURNING *
  SQL

  IncrementAccountStatusCount = one <<~SQL
    INSERT INTO account_stats (account_id, statuses_count, last_status_at, created_at, updated_at)
    VALUES (:account_id, 1, :status_created_at, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT (account_id) DO UPDATE
    SET statuses_count = account_stats.statuses_count + 1,
        updated_at = CURRENT_TIMESTAMP,
        last_status_at = GREATEST(account_stats.last_status_at, EXCLUDED.last_status_at)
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

  DecrementAccountStatusCount = one <<~SQL
    UPDATE account_stats SET statuses_count = GREATEST(statuses_count - 1, 0), updated_at = CURRENT_TIMESTAMP
    WHERE account_id = :account_id
    RETURNING *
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

  AddStatusTag = exec <<~SQL
    INSERT INTO statuses_tags (status_id, tag_id) VALUES (:status_id, :tag_id)
    ON CONFLICT DO NOTHING
  SQL
  RemoveStatusTag = exec 'DELETE FROM statuses_tags WHERE status_id = :status_id AND tag_id = :tag_id'
  DeleteStatusTags = exec 'DELETE FROM statuses_tags WHERE status_id = :status_id'

  AttachMediaAttachment = exec <<~SQL
    UPDATE media_attachments SET status_id = :status_id /*timestamp*/ WHERE id = :id
  SQL
  AttachMediaAttachment.optional :timestamp, ', updated_at = :updated_at'
  AttachMediaAttachment.variant(:timestamp)

  AttachMediaAttachmentsByIds = exec <<~SQL
    UPDATE media_attachments SET status_id = :status_id, updated_at = :updated_at
    WHERE id = ANY(:ids::bigint[])
  SQL

  AccountMediaForUpdate = many(<<~SQL).skip_if_empty(:ids)
    SELECT * FROM media_attachments
    WHERE account_id = :account_id AND scheduled_status_id IS NULL
      AND (status_id IS NULL OR status_id = :status_id)
      AND id = ANY(:ids::bigint[]) /*lock*/
  SQL
  AccountMediaForUpdate.optional(:lock, 'ORDER BY id FOR UPDATE')

  MediaByIds = many(<<~SQL).skip_if_empty(:ids)
    SELECT * FROM media_attachments WHERE id = ANY(:ids::bigint[]) ORDER BY id ASC
  SQL

  MediaByScheduledStatus = many <<~SQL
    SELECT * FROM media_attachments WHERE scheduled_status_id = :scheduled_status_id ORDER BY id ASC
  SQL

  MediaCollection = many <<~SQL
    SELECT * FROM media_attachments WHERE TRUE
      /*account_id*/ /*account_null*/ /*scheduled_status_id*/ /*status_id*/ /*status_null*/ /*ids*/ /*id*/
      /*attached*/ /*local*/ /*shortcode*/
    ORDER BY id ASC
  SQL
  MediaCollection
    .optional(:account_id, 'AND account_id = :account_id')
    .optional(:account_null, 'AND account_id IS NULL')
    .optional(:scheduled_status_id, 'AND scheduled_status_id = :scheduled_status_id')
    .optional(:status_id, 'AND status_id = :status_id')
    .optional(:status_null, 'AND status_id IS NULL')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:id, 'AND id = :id')
    .optional(:attached, 'AND (status_id IS NOT NULL OR scheduled_status_id IS NOT NULL)')
    .optional(:local, "AND remote_url = ''")
    .optional(:shortcode, 'AND shortcode = :shortcode')

  UnattachedMediaForAccount = many(<<~SQL).skip_if_empty(:ids)
    SELECT * FROM media_attachments
    WHERE account_id = :account_id AND status_id IS NULL AND scheduled_status_id IS NULL
      AND id = ANY(:ids::bigint[]) /*lock*/
  SQL
  UnattachedMediaForAccount.optional(:lock, 'ORDER BY id FOR UPDATE')

  MediaForAccount = many <<~SQL
    SELECT * FROM media_attachments WHERE account_id = :account_id ORDER BY id ASC
  SQL

  SilenceMentions = exec <<~SQL
    UPDATE mentions SET silent = TRUE, updated_at = :updated_at
    WHERE id = ANY(:ids::bigint[]) AND NOT silent
  SQL

  DeleteTaggedObjectsByIds = exec 'DELETE FROM tagged_objects WHERE id = ANY(:ids::bigint[])'

  KnownSearchableInstanceDomains = many(<<~SQL).skip_if_empty(:domains)
    SELECT domain FROM instances
    WHERE domain = ANY(:domains::varchar[])
      AND domain NOT IN (SELECT domain FROM domain_blocks)
  SQL

  MentionExistsForAccount = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM mentions WHERE account_id = :account_id AND status_id = :status_id AND NOT silent)
  SQL

  StatusMentions = many <<~SQL
    SELECT m.* FROM mentions m WHERE m.status_id = ANY(:ids::bigint[]) AND NOT m.silent ORDER BY m.id
  SQL

  FindConversation = one 'SELECT * FROM conversations WHERE id = :id'
  ConversationByParentAccountAndId = one <<~SQL
    SELECT * FROM conversations WHERE parent_account_id = :parent_account_id AND id = :id
  SQL
  ConversationByUri = one 'SELECT * FROM conversations WHERE uri = :uri LIMIT 1'
  ConversationsByUri = many 'SELECT * FROM conversations WHERE uri = :uri ORDER BY id'
  ConversationsByIds = many('SELECT * FROM conversations WHERE id = ANY(:ids::bigint[])').skip_if_empty(:ids)
  StatusesForConversation = many <<~SQL
    SELECT * FROM statuses WHERE conversation_id = :conversation_id AND deleted_at IS NULL ORDER BY id DESC
  SQL
  InsertConversationForUri = one <<~SQL
    INSERT INTO conversations (uri, created_at, updated_at) VALUES (:uri, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT (uri) WHERE uri IS NOT NULL DO NOTHING
    RETURNING *
  SQL
  SetConversationRoot = one <<~SQL
    UPDATE conversations SET parent_status_id = :parent_status_id, parent_account_id = :parent_account_id,
      updated_at = CURRENT_TIMESTAMP
    WHERE id = :id AND parent_status_id IS NULL
    RETURNING *
  SQL
  LocalConversations = many 'SELECT * FROM conversations WHERE uri IS NULL'
  InsertConversation = one <<~SQL
    INSERT INTO conversations (created_at, parent_account_id, parent_status_id, updated_at, uri)
    VALUES (:created_at, :parent_account_id, :parent_status_id, :updated_at, :uri)
    RETURNING *
  SQL
  UpdateConversation = one <<~SQL
    UPDATE conversations SET parent_account_id = :parent_account_id, parent_status_id = :parent_status_id,
      updated_at = :updated_at, uri = :uri
    WHERE id = :id RETURNING *
  SQL
  DeleteConversation = exec 'DELETE FROM conversations WHERE id = :id'
  ConversationByParentStatus = one 'SELECT * FROM conversations WHERE parent_status_id = :parent_status_id LIMIT 1'

  FindQuote = one 'SELECT * FROM quotes WHERE id = :id'
  QuoteSelection = many <<~SQL
    SELECT * FROM quotes WHERE TRUE /*account_id*/ /*id*/ /*quoted_account_id*/ /*quoted_status_id*/ /*status_id*/
    ORDER BY id
  SQL
  QuoteSelection.optional(:account_id, 'AND account_id = :account_id')
    .optional(:id, 'AND id = :id')
    .optional(:quoted_account_id, 'AND quoted_account_id = :quoted_account_id')
    .optional(:quoted_status_id, 'AND quoted_status_id = :quoted_status_id')
    .optional(:status_id, 'AND status_id = :status_id')
  FindAcceptedQuoteAuthorization = one <<~SQL
    SELECT * FROM quotes WHERE id = :id AND quoted_account_id = :quoted_account_id AND state = 1
  SQL
  LockQuote = one 'SELECT * FROM quotes WHERE id = :id FOR UPDATE'
  TouchQuote = one 'UPDATE quotes SET updated_at = :updated_at WHERE id = :id RETURNING updated_at'
  IncrementQuoteCount = exec <<~SQL
    INSERT INTO status_stats (status_id, quotes_count, created_at, updated_at)
    VALUES (:status_id, 1, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT (status_id) DO UPDATE
      SET quotes_count = GREATEST(status_stats.quotes_count, 0) + 1, updated_at = CURRENT_TIMESTAMP
  SQL
  DecrementQuoteCount = exec <<~SQL
    UPDATE status_stats SET quotes_count = GREATEST(quotes_count - 1, 0), updated_at = CURRENT_TIMESTAMP
    WHERE status_id = :status_id
  SQL
  QuoteForStatus = one 'SELECT * FROM quotes WHERE status_id = :status_id LIMIT 1'
  QuoteRequestByActivityUri = one <<~SQL
    SELECT * FROM quotes WHERE activity_uri = :activity_uri AND quoted_account_id = :quoted_account_id LIMIT 1
  SQL
  RevocableQuoteByApprovalUri = one <<~SQL
    SELECT * FROM quotes WHERE approval_uri = :approval_uri AND quoted_account_id = :quoted_account_id
      AND state IN (0, 1)
    LIMIT 1
  SQL
  QuoteByAccountAndQuotedStatus = one <<~SQL
    SELECT * FROM quotes WHERE account_id = :account_id AND quoted_status_id = :quoted_status_id LIMIT 1
  SQL
  InsertQuote = one <<~SQL
    INSERT INTO quotes (account_id, activity_uri, approval_uri, legacy, state, created_at, updated_at,
                        quoted_account_id, quoted_status_id, status_id)
    VALUES (:account_id, :activity_uri, :approval_uri, :legacy, :state, :created_at, :updated_at,
            :quoted_account_id, :quoted_status_id, :status_id)
    RETURNING *
  SQL
  UpdateQuote = one <<~SQL
    UPDATE quotes SET account_id = :account_id, activity_uri = :activity_uri, approval_uri = :approval_uri,
      legacy = :legacy, state = :state, updated_at = :updated_at, quoted_account_id = :quoted_account_id,
      quoted_status_id = :quoted_status_id, status_id = :status_id
    WHERE id = :id RETURNING *
  SQL
  DeleteQuote = exec 'DELETE FROM quotes WHERE id = :id'

  FindPoll = one 'SELECT * FROM polls WHERE id = :id'
  PollForStatus = one 'SELECT * FROM polls WHERE status_id = :status_id LIMIT 1'
  InsertPoll = one <<~SQL
    INSERT INTO polls (account_id, status_id, cached_tallies, expires_at, hide_totals, last_fetched_at,
                       lock_version, multiple, options, voters_count, votes_count, created_at, updated_at)
    VALUES (:account_id, :status_id, :cached_tallies::bigint[], :expires_at, :hide_totals, :last_fetched_at,
            :lock_version, :multiple, :options::varchar[], :voters_count, :votes_count, :created_at, :updated_at)
    RETURNING *
  SQL
  UpdatePoll = one <<~SQL
    UPDATE polls SET
      account_id = CASE WHEN 'account_id' = ANY(:columns::text[]) THEN :account_id ELSE account_id END,
      status_id = CASE WHEN 'status_id' = ANY(:columns::text[]) THEN :status_id ELSE status_id END,
      cached_tallies = CASE WHEN 'cached_tallies' = ANY(:columns::text[]) THEN :cached_tallies::bigint[] ELSE cached_tallies END,
      expires_at = CASE WHEN 'expires_at' = ANY(:columns::text[]) THEN :expires_at ELSE expires_at END,
      hide_totals = CASE WHEN 'hide_totals' = ANY(:columns::text[]) THEN :hide_totals ELSE hide_totals END,
      last_fetched_at = CASE WHEN 'last_fetched_at' = ANY(:columns::text[]) THEN :last_fetched_at ELSE last_fetched_at END,
      multiple = CASE WHEN 'multiple' = ANY(:columns::text[]) THEN :multiple ELSE multiple END,
      options = CASE WHEN 'options' = ANY(:columns::text[]) THEN :options::varchar[] ELSE options END,
      voters_count = CASE WHEN 'voters_count' = ANY(:columns::text[]) THEN :voters_count ELSE voters_count END,
      votes_count = CASE WHEN 'votes_count' = ANY(:columns::text[]) THEN :votes_count ELSE votes_count END,
      updated_at = CASE WHEN 'updated_at' = ANY(:columns::text[]) THEN :updated_at ELSE updated_at END,
      lock_version = lock_version + 1
    WHERE id = :id AND lock_version = :lock_version
    RETURNING *
  SQL
  DeletePoll = exec 'DELETE FROM polls WHERE id = :id'

  FindMention = one 'SELECT * FROM mentions WHERE id = :id'
  InsertMention = one <<~SQL
    INSERT INTO mentions (account_id, status_id, silent, created_at, updated_at)
    VALUES (:account_id, :status_id, :silent, :created_at, :updated_at)
    RETURNING *
  SQL
  UpdateMention = one <<~SQL
    UPDATE mentions SET account_id = :account_id, status_id = :status_id, silent = :silent,
      updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  DeleteMention = exec 'DELETE FROM mentions WHERE id = :id'

  MentionExists = value <<~SQL
    SELECT EXISTS (
      SELECT 1 FROM mentions WHERE account_id = :account_id AND status_id = :status_id AND id <> :exclude_id
    )
  SQL

  FindTag = one 'SELECT * FROM tags WHERE id = :id'
  TagMatchingName = many(<<~SQL).skip_if_empty(:names)
    SELECT * FROM tags WHERE lower(name) = ANY(:names::varchar[])
  SQL
  TagMatchingPrefix = many <<~SQL
    SELECT * FROM tags WHERE lower(name) LIKE lower(:pattern) ORDER BY LENGTH(name) ASC, name ASC LIMIT :limit OFFSET :offset
  SQL
  TagsByIds = many(<<~SQL).skip_if_empty(:ids)
    SELECT * FROM tags WHERE id = ANY(:ids::bigint[])
  SQL
  TagByName = one 'SELECT * FROM tags WHERE lower(name) = lower(:name) LIMIT 1'
  UsableTagByName = one 'SELECT * FROM tags WHERE lower(name) = lower(:name) AND usable IS NOT FALSE LIMIT 1'
  InsertTag = one <<~SQL
    INSERT INTO tags (display_name, last_status_at, listable, max_score, max_score_at, name,
                      requested_review_at, reviewed_at, trendable, usable, created_at, updated_at)
    VALUES (:display_name, :last_status_at, :listable, :max_score, :max_score_at, :name,
            :requested_review_at, :reviewed_at, :trendable, :usable, :created_at, :updated_at)
    RETURNING *
  SQL
  UpdateTag = one <<~SQL
    UPDATE tags SET display_name = :display_name, last_status_at = :last_status_at, listable = :listable,
      max_score = :max_score, max_score_at = :max_score_at, name = :name,
      requested_review_at = :requested_review_at, reviewed_at = :reviewed_at,
      trendable = :trendable, usable = :usable, updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  DeleteTag = exec 'DELETE FROM tags WHERE id = :id'
  TagsByNames = many(<<~SQL).skip_if_empty(:names)
    SELECT t.* FROM tags t WHERE lower(t.name) = ANY(:names::varchar[])
  SQL
  TagNamesForStatus = many 'SELECT t.name FROM tags t JOIN statuses_tags st ON st.tag_id = t.id WHERE st.status_id = :status_id'
  StatusIdsForTag = column 'SELECT status_id FROM statuses_tags WHERE tag_id = :tag_id ORDER BY status_id DESC LIMIT :limit'

  FindTaggedObject = one <<~SQL
    SELECT id, ap_type, object_type, uri, status_id, created_at, updated_at,
           object_id AS tagged_object_id
    FROM tagged_objects WHERE id = :id
  SQL
  InsertTaggedObject = one <<~SQL
    INSERT INTO tagged_objects (ap_type, object_type, uri, object_id, status_id, created_at, updated_at)
    VALUES (:ap_type, :object_type, :uri, :object_id, :status_id, :created_at, :updated_at)
    RETURNING id, ap_type, object_type, uri, status_id, created_at, updated_at, object_id AS tagged_object_id
  SQL
  UpdateTaggedObject = one <<~SQL
    UPDATE tagged_objects SET ap_type = :ap_type, object_type = :object_type, uri = :uri,
      object_id = :object_id, status_id = :status_id, updated_at = :updated_at
    WHERE id = :id RETURNING id, ap_type, object_type, uri, status_id, created_at, updated_at, object_id AS tagged_object_id
  SQL
  DeleteTaggedObject = exec 'DELETE FROM tagged_objects WHERE id = :id'

  FindPreviewCardByUrl = one 'SELECT * FROM preview_cards WHERE url = :url LIMIT 1'
  FindPreviewCardByUrlWithAllowedTrend = one <<~SQL
    SELECT pc.* FROM preview_cards pc
    INNER JOIN preview_card_trends pct ON pct.preview_card_id = pc.id
    WHERE pc.url = :url AND pct.allowed = TRUE
    LIMIT 1
  SQL

  FindPreviewCardsStatus = one <<~SQL
    SELECT * FROM preview_cards_statuses WHERE status_id = :status_id LIMIT 1
  SQL
  FindPreviewCard = one 'SELECT * FROM preview_cards WHERE id = :id'
  InsertPreviewCardsStatus = exec <<~SQL
    INSERT INTO preview_cards_statuses (url, preview_card_id, status_id)
    VALUES (:url, :preview_card_id, :status_id)
    ON CONFLICT (preview_card_id, status_id) DO UPDATE SET url = :url
  SQL
  DeletePreviewCardsStatus = exec 'DELETE FROM preview_cards_statuses WHERE status_id = :status_id'
  InsertPreviewCard = one <<~SQL
    INSERT INTO preview_cards (author_name, author_url, blurhash, description, embed_url, height, html,
                               image_content_type, image_description, image_file_name, image_file_size,
                               image_storage_schema_version, image_updated_at, language, link_type,
                               max_score, max_score_at, provider_name, provider_url, published_at,
                               title, trendable, type, url, width, created_at, updated_at,
                               author_account_id, unverified_author_account_id)
    VALUES (:author_name, :author_url, :blurhash, :description, :embed_url, :height, :html,
            :image_content_type, :image_description, :image_file_name, :image_file_size,
            :image_storage_schema_version, :image_updated_at, :language, :link_type,
            :max_score, :max_score_at, :provider_name, :provider_url, :published_at,
            :title, :trendable, :type, :url, :width, :created_at, :updated_at,
            :author_account_id, :unverified_author_account_id)
    RETURNING *
  SQL
  UpdatePreviewCard = one <<~SQL
    UPDATE preview_cards SET author_name = :author_name, author_url = :author_url, blurhash = :blurhash,
      description = :description, embed_url = :embed_url, height = :height, html = :html,
      image_content_type = :image_content_type, image_description = :image_description,
      image_file_name = :image_file_name, image_file_size = :image_file_size,
      image_storage_schema_version = :image_storage_schema_version, image_updated_at = :image_updated_at,
      language = :language, link_type = :link_type, max_score = :max_score, max_score_at = :max_score_at,
      provider_name = :provider_name, provider_url = :provider_url, published_at = :published_at,
      title = :title, trendable = :trendable, type = :type, url = :url, width = :width,
      updated_at = :updated_at, author_account_id = :author_account_id,
      unverified_author_account_id = :unverified_author_account_id
    WHERE id = :id RETURNING *
  SQL
  DeletePreviewCard = exec 'DELETE FROM preview_cards WHERE id = :id'

  FindStatusEdit = one 'SELECT * FROM status_edits WHERE id = :id'
  StatusEditsForStatus = many 'SELECT * FROM status_edits WHERE status_id = :status_id ORDER BY id ASC'
  InsertStatusEdit = one <<~SQL
    INSERT INTO status_edits (media_descriptions, ordered_media_attachment_ids, poll_options,
                              sensitive, spoiler_text, text, account_id, quote_id, status_id,
                              created_at, updated_at)
    VALUES (:media_descriptions::varchar[], :ordered_media_attachment_ids::bigint[], :poll_options::varchar[],
            :sensitive, :spoiler_text, :text, :account_id, :quote_id, :status_id,
            :created_at, :updated_at)
    RETURNING *
  SQL
  DeleteStatusEdit = exec 'DELETE FROM status_edits WHERE id = :id'

  FindStatusPin = one 'SELECT * FROM status_pins WHERE id = :id'
  InsertStatusPin = one <<~SQL
    INSERT INTO status_pins (account_id, status_id, created_at, updated_at)
    VALUES (:account_id, :status_id, :created_at, :updated_at) RETURNING *
  SQL
  LockPinOwner = one 'SELECT id FROM accounts WHERE id = :id FOR NO KEY UPDATE'
  UpdateStatusPin = one <<~SQL
    UPDATE status_pins SET account_id = :account_id, status_id = :status_id, updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  DeleteStatusPin = exec 'DELETE FROM status_pins WHERE id = :id'
  StatusPinsForAccount = many 'SELECT * FROM status_pins WHERE account_id = :account_id AND status_id = ANY(:ids::bigint[])'

  StatusTrendsOrdered = many <<~SQL
    SELECT * FROM status_trends WHERE TRUE /*allowed*/ ORDER BY score DESC, id DESC
  SQL
  StatusTrendsOrdered.optional(:allowed, <<~SQL.squish)
    AND allowed AND NOT EXISTS (
      SELECT 1 FROM status_trends AS rival
      WHERE rival.account_id = status_trends.account_id AND rival.score > status_trends.score
    )
  SQL
  TagTrendsOrdered = many <<~SQL
    SELECT * FROM tag_trends WHERE TRUE /*allowed*/ ORDER BY score DESC, id DESC
  SQL
  TagTrendsOrdered.optional(:allowed, 'AND allowed = TRUE')
  PreviewCardTrendsOrdered = many <<~SQL
    SELECT * FROM preview_card_trends WHERE TRUE /*allowed*/ ORDER BY score DESC, id DESC
  SQL
  PreviewCardTrendsOrdered.optional(:allowed, 'AND allowed = TRUE')
  PreviewCardsByIds = many(<<~SQL).skip_if_empty(:ids)
    SELECT * FROM preview_cards WHERE id = ANY(:ids::bigint[])
  SQL
  FindStatusTrend = one 'SELECT * FROM status_trends WHERE id = :id'
  StatusTrendByStatus = one 'SELECT * FROM status_trends WHERE status_id = :status_id'
  InsertStatusTrend = one <<~SQL
    INSERT INTO status_trends (allowed, language, rank, score, account_id, status_id)
    VALUES (:allowed, :language, :rank, :score, :account_id, :status_id) RETURNING *
  SQL
  UpdateStatusTrend = one <<~SQL
    UPDATE status_trends SET allowed = :allowed, language = :language, rank = :rank, score = :score,
      account_id = :account_id, status_id = :status_id
    WHERE id = :id RETURNING *
  SQL
  DeleteStatusTrend = exec 'DELETE FROM status_trends WHERE id = :id'

  FindTagTrend = one 'SELECT * FROM tag_trends WHERE id = :id'
  TagTrendByTag = one 'SELECT * FROM tag_trends WHERE tag_id = :tag_id LIMIT 1'
  InsertTagTrend = one <<~SQL
    INSERT INTO tag_trends (allowed, language, rank, score, tag_id)
    VALUES (:allowed, :language, :rank, :score, :tag_id) RETURNING *
  SQL
  UpdateTagTrend = one <<~SQL
    UPDATE tag_trends SET allowed = :allowed, language = :language, rank = :rank, score = :score,
      tag_id = :tag_id
    WHERE id = :id RETURNING *
  SQL
  DeleteTagTrend = exec 'DELETE FROM tag_trends WHERE id = :id'

  FindPreviewCardTrend = one 'SELECT * FROM preview_card_trends WHERE id = :id'
  PreviewCardTrendByCard = one 'SELECT * FROM preview_card_trends WHERE preview_card_id = :preview_card_id LIMIT 1'
  InsertPreviewCardTrend = one <<~SQL
    INSERT INTO preview_card_trends (allowed, language, rank, score, preview_card_id)
    VALUES (:allowed, :language, :rank, :score, :preview_card_id) RETURNING *
  SQL
  UpdatePreviewCardTrend = one <<~SQL
    UPDATE preview_card_trends SET allowed = :allowed, language = :language, rank = :rank,
      score = :score, preview_card_id = :preview_card_id
    WHERE id = :id RETURNING *
  SQL
  DeletePreviewCardTrend = exec 'DELETE FROM preview_card_trends WHERE id = :id'

  FindPreviewCardProvider = one 'SELECT * FROM preview_card_providers WHERE id = :id'
  PreviewCardProvidersByDomains = many(<<~SQL).skip_if_empty(:domains)
    SELECT * FROM preview_card_providers WHERE lower(domain) = ANY(:domains::varchar[])
  SQL
  PreviewCardProviderByDomain = one 'SELECT * FROM preview_card_providers WHERE domain = :domain LIMIT 1'
  InsertPreviewCardProvider = one <<~SQL
    INSERT INTO preview_card_providers (domain, icon_content_type, icon_file_name, icon_file_size,
                                        icon_updated_at, requested_review_at, reviewed_at, trendable,
                                        created_at, updated_at)
    VALUES (:domain, :icon_content_type, :icon_file_name, :icon_file_size,
            :icon_updated_at, :requested_review_at, :reviewed_at, :trendable,
            :created_at, :updated_at) RETURNING *
  SQL
  UpdatePreviewCardProvider = one <<~SQL
    UPDATE preview_card_providers SET domain = :domain, icon_content_type = :icon_content_type,
      icon_file_name = :icon_file_name, icon_file_size = :icon_file_size, icon_updated_at = :icon_updated_at,
      requested_review_at = :requested_review_at, reviewed_at = :reviewed_at, trendable = :trendable,
      updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  DeletePreviewCardProvider = exec 'DELETE FROM preview_card_providers WHERE id = :id'

  FindCustomEmoji = one 'SELECT * FROM custom_emojis WHERE id = :id'
  EmojiByLocalShortcode = one 'SELECT * FROM custom_emojis WHERE domain IS NULL AND shortcode = :shortcode LIMIT 1'
  EmojiByRemoteShortcode = one 'SELECT * FROM custom_emojis WHERE domain = :domain AND shortcode = :shortcode LIMIT 1'
  LocalEmojis = many 'SELECT * FROM custom_emojis WHERE domain IS NULL ORDER BY shortcode ASC'
  ListedCustomEmojis = many 'SELECT * FROM custom_emojis WHERE domain IS NULL AND disabled = FALSE AND visible_in_picker = TRUE ORDER BY shortcode ASC'
  RemoteEmojis = many 'SELECT * FROM custom_emojis WHERE domain IS NOT NULL ORDER BY domain ASC, shortcode ASC'
  EmojiSearch = many 'SELECT * FROM custom_emojis WHERE shortcode ILIKE :pattern ORDER BY shortcode ASC'
  EmojiByShortcode = one 'SELECT * FROM custom_emojis WHERE shortcode = :shortcode LIMIT 1'
  LocalEmojiCounterparts = many(<<~SQL).skip_if_empty(:shortcodes)
    SELECT * FROM custom_emojis WHERE domain IS NULL AND shortcode = ANY(:shortcodes::text[])
  SQL
  CustomEmojis = many <<~SQL
    SELECT * FROM custom_emojis
    WHERE TRUE
      /*local*/ /*remote*/ /*enabled*/ /*disabled*/
      /*domain*/ /*domains*/ /*domain_subdomains*/ /*category_id*/ /*ids*/
      /*shortcode*/ /*shortcode_lower*/ /*pattern*/ /*none*/
    /*order*/ /*page*/
  SQL
  CustomEmojis.optional(:local, 'AND domain IS NULL')
    .optional(:remote, 'AND domain IS NOT NULL')
    .optional(:enabled, 'AND disabled = FALSE')
    .optional(:disabled, 'AND disabled = TRUE')
    .optional(:domain, 'AND domain = :domain')
    .optional(:domains, 'AND domain = ANY(:domains::text[])')
    .optional(:domain_subdomains, "AND (domain = :domain OR right(domain, length(:domain) + 1) = ('.' || :domain))")
    .optional(:category_id, 'AND category_id = :category_id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:shortcode, 'AND shortcode = :shortcode')
    .optional(:shortcode_lower, 'AND lower(shortcode) = lower(:shortcode_lower)')
    .optional(:pattern, 'AND shortcode ILIKE :pattern')
    .optional(:none, 'AND FALSE')
    .optional(:alphabetic, order: 'ORDER BY domain ASC, shortcode ASC, id ASC')
    .optional(:category_order, order: <<~SQL.squish)
      ORDER BY (SELECT name FROM custom_emoji_categories WHERE id = custom_emojis.category_id) ASC NULLS FIRST,
        shortcode ASC, id ASC
    SQL
    .optional(:page, 'LIMIT :limit OFFSET :offset')
  CountFilteredCustomEmojis = value <<~SQL
    SELECT COUNT(*) FROM custom_emojis
    WHERE TRUE
      /*local*/ /*remote*/ /*enabled*/ /*disabled*/
      /*domain*/ /*domains*/ /*domain_subdomains*/ /*category_id*/ /*ids*/
      /*shortcode*/ /*shortcode_lower*/ /*pattern*/ /*none*/
  SQL
  CountFilteredCustomEmojis.optional(:local, 'AND domain IS NULL')
    .optional(:remote, 'AND domain IS NOT NULL')
    .optional(:enabled, 'AND disabled = FALSE')
    .optional(:disabled, 'AND disabled = TRUE')
    .optional(:domain, 'AND domain = :domain')
    .optional(:domains, 'AND domain = ANY(:domains::text[])')
    .optional(:domain_subdomains, "AND (domain = :domain OR right(domain, length(:domain) + 1) = ('.' || :domain))")
    .optional(:category_id, 'AND category_id = :category_id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:shortcode, 'AND shortcode = :shortcode')
    .optional(:shortcode_lower, 'AND lower(shortcode) = lower(:shortcode_lower)')
    .optional(:pattern, 'AND shortcode ILIKE :pattern')
    .optional(:none, 'AND FALSE')
  InsertCustomEmoji = one <<~SQL
    INSERT INTO custom_emojis (disabled, domain, image_content_type, image_file_name, image_file_size,
                               image_remote_url, image_storage_schema_version, image_updated_at,
                               shortcode, uri, visible_in_picker, category_id, created_at, updated_at)
    VALUES (:disabled, :domain, :image_content_type, :image_file_name, :image_file_size,
            :image_remote_url, :image_storage_schema_version, :image_updated_at,
            :shortcode, :uri, :visible_in_picker, :category_id, :created_at, :updated_at)
    RETURNING *
  SQL
  UpdateCustomEmoji = one <<~SQL
    UPDATE custom_emojis SET disabled = :disabled, domain = :domain, image_content_type = :image_content_type,
      image_file_name = :image_file_name, image_file_size = :image_file_size, image_remote_url = :image_remote_url,
      image_storage_schema_version = :image_storage_schema_version, image_updated_at = :image_updated_at,
      shortcode = :shortcode, uri = :uri, visible_in_picker = :visible_in_picker, category_id = :category_id,
      updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  DeleteCustomEmoji = exec 'DELETE FROM custom_emojis WHERE id = :id'

  FindMediaAttachment = one 'SELECT * FROM media_attachments WHERE id = :id'
  FirstMediaAttachment = one 'SELECT * FROM media_attachments ORDER BY id LIMIT 1'
  MediaForStatusIds = many(<<~SQL).skip_if_empty(:ids)
    SELECT * FROM media_attachments WHERE status_id = ANY(:ids::bigint[]) ORDER BY id ASC
  SQL
  InsertMediaAttachment = one <<~SQL
    INSERT INTO media_attachments (
      account_id, status_id, scheduled_status_id, blurhash, description, file_content_type,
      file_file_name, file_file_size, file_meta, file_storage_schema_version, file_updated_at,
      processing, remote_url, shortcode, thumbnail_content_type, thumbnail_file_name,
      thumbnail_file_size, thumbnail_remote_url, thumbnail_storage_schema_version,
      thumbnail_updated_at, type, created_at, updated_at
    ) VALUES (
      :account_id, :status_id, :scheduled_status_id, :blurhash, :description, :file_content_type,
      :file_file_name, :file_file_size, :file_meta::json, :file_storage_schema_version, :file_updated_at,
      :processing, :remote_url, :shortcode, :thumbnail_content_type, :thumbnail_file_name,
      :thumbnail_file_size, :thumbnail_remote_url, :thumbnail_storage_schema_version,
      :thumbnail_updated_at, :type, :created_at, :updated_at
    ) RETURNING *
  SQL
  UpdateMediaAttachment = one <<~SQL
    UPDATE media_attachments SET account_id = :account_id, status_id = :status_id,
      scheduled_status_id = :scheduled_status_id, blurhash = :blurhash, description = :description,
      file_content_type = :file_content_type, file_file_name = :file_file_name,
      file_file_size = :file_file_size, file_meta = :file_meta::json,
      file_storage_schema_version = :file_storage_schema_version, file_updated_at = :file_updated_at,
      processing = :processing, remote_url = :remote_url, shortcode = :shortcode,
      thumbnail_content_type = :thumbnail_content_type, thumbnail_file_name = :thumbnail_file_name,
      thumbnail_file_size = :thumbnail_file_size, thumbnail_remote_url = :thumbnail_remote_url,
      thumbnail_storage_schema_version = :thumbnail_storage_schema_version,
      thumbnail_updated_at = :thumbnail_updated_at, type = :type, updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  DeleteMediaAttachment = exec 'DELETE FROM media_attachments WHERE id = :id'
  MediaAttachmentByShortcode = one 'SELECT * FROM media_attachments WHERE shortcode = :shortcode LIMIT 1'

  FindAccountConversation = one 'SELECT * FROM account_conversations WHERE id = :id'
  InsertAccountConversation = one <<~SQL
    INSERT INTO account_conversations (account_id, conversation_id, last_status_id, lock_version,
                                       participant_account_ids, status_ids, unread)
    VALUES (:account_id, :conversation_id, :last_status_id, :lock_version,
            :participant_account_ids::bigint[], :status_ids::bigint[], :unread)
    RETURNING *
  SQL
  UpdateAccountConversation = one <<~SQL
    UPDATE account_conversations SET last_status_id = :last_status_id, lock_version = :lock_version,
      participant_account_ids = :participant_account_ids::bigint[], status_ids = :status_ids::bigint[],
      unread = :unread
    WHERE id = :id RETURNING *
  SQL
  DeleteAccountConversation = exec 'DELETE FROM account_conversations WHERE id = :id'
  AccountConversationsByMaxId = many <<~SQL
    SELECT * FROM account_conversations
    WHERE account_id = :account_id
      AND (:max_id::bigint IS NULL OR last_status_id < :max_id)
      AND (:since_id::bigint IS NULL OR last_status_id > :since_id)
    ORDER BY last_status_id DESC LIMIT :limit
  SQL
  AccountConversationsByMinId = many <<~SQL
    SELECT * FROM account_conversations
    WHERE account_id = :account_id
      AND (:min_id::bigint IS NULL OR last_status_id > :min_id)
      AND (:max_id::bigint IS NULL OR last_status_id < :max_id)
    ORDER BY last_status_id ASC LIMIT :limit
  SQL
  AccountConversationsForAccount = many <<~SQL
    SELECT * FROM account_conversations WHERE account_id = :account_id ORDER BY last_status_id DESC
  SQL
  FindAccountConversationForAccount = one <<~SQL
    SELECT * FROM account_conversations WHERE id = :id AND account_id = :account_id
  SQL
  AccountConversationMatching = one <<~SQL
    SELECT * FROM account_conversations
    WHERE account_id = :account_id AND conversation_id = :conversation_id
      AND participant_account_ids = :participant_account_ids::bigint[] LIMIT 1
  SQL

  AccountConversationsContainingStatus = many <<~SQL
    SELECT * FROM account_conversations
    WHERE conversation_id = :conversation_id AND :status_id = ANY(status_ids)
    ORDER BY id FOR UPDATE
  SQL

  FindCollection = one 'SELECT * FROM collections WHERE id = :id'
  CollectionByUri = one 'SELECT * FROM collections WHERE uri = :uri LIMIT 1'
  InsertCollection = one <<~SQL
    INSERT INTO collections (id, description, description_html, discoverable, item_count, language, local,
                             name, original_number_of_items, sensitive, uri, url, account_id, tag_id,
                             created_at, updated_at)
    VALUES (COALESCE(:id::bigint, timestamp_id('collections')), :description, :description_html, :discoverable, :item_count, :language, :local,
            :name, :original_number_of_items, :sensitive, :uri, :url, :account_id, :tag_id,
            :created_at, :updated_at) RETURNING *
  SQL
  UpdateCollection = one <<~SQL
    UPDATE collections SET description = :description, description_html = :description_html,
      discoverable = :discoverable, language = :language, local = :local,
      name = :name, original_number_of_items = :original_number_of_items, sensitive = :sensitive,
      uri = :uri, url = :url, account_id = :account_id, tag_id = :tag_id, updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  DeleteCollection = exec 'DELETE FROM collections WHERE id = :id'
  CollectionItemsFor = many 'SELECT * FROM collection_items WHERE collection_id = :collection_id ORDER BY position ASC, id ASC'
  CollectionsByAccount = many 'SELECT * FROM collections WHERE account_id = :account_id ORDER BY id DESC'
  CollectionsByIds = many(<<~SQL).skip_if_empty(:ids)
    SELECT * FROM collections WHERE id = ANY(:ids::bigint[]) ORDER BY id
  SQL
  DiscoverableCollections = many 'SELECT * FROM collections WHERE discoverable = TRUE ORDER BY id DESC'
  NonDiscoverableCollections = many 'SELECT * FROM collections WHERE discoverable = FALSE ORDER BY id DESC'
  LocalCollections = many 'SELECT * FROM collections WHERE local = TRUE ORDER BY id DESC'
  RemoteCollections = many 'SELECT * FROM collections WHERE local = FALSE ORDER BY id DESC'

  LocalFeatureRequest = one <<~SQL
    SELECT i.* FROM collection_items i JOIN collections c ON c.id = i.collection_id
    WHERE c.local AND i.account_id = :account_id AND i.activity_uri = :activity_uri
    LIMIT 1
  SQL
  LocalFeatureAuthorization = one <<~SQL
    SELECT i.* FROM collection_items i JOIN collections c ON c.id = i.collection_id
    WHERE c.local AND i.account_id = :account_id AND i.approval_uri = :approval_uri
    LIMIT 1
  SQL
  FindCollectionItem = one 'SELECT * FROM collection_items WHERE id = :id'
  CollectionItemByUri = one 'SELECT * FROM collection_items WHERE uri = :uri LIMIT 1'
  CollectionItemsByAccount = many 'SELECT * FROM collection_items WHERE account_id = :account_id ORDER BY id DESC'
  InsertCollectionItem = one <<~SQL
    INSERT INTO collection_items (id, activity_uri, approval_last_verified_at, approval_uri, object_uri,
                                  position, state, uri, account_id, collection_id, created_at, updated_at)
    VALUES (COALESCE(:id::bigint, timestamp_id('collection_items')), :activity_uri, :approval_last_verified_at, :approval_uri, :object_uri,
            :position, :state, :uri, :account_id, :collection_id, :created_at, :updated_at)
    RETURNING *
  SQL
  UpdateCollectionItem = one <<~SQL
    UPDATE collection_items SET activity_uri = :activity_uri, approval_last_verified_at = :approval_last_verified_at,
      approval_uri = :approval_uri, object_uri = :object_uri, position = :position, state = :state,
      uri = :uri, account_id = :account_id, collection_id = :collection_id, updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  ExpiredCollectionItems = many <<~SQL
    SELECT id, collection_id FROM collection_items
    WHERE state = ANY(:states::integer[]) AND updated_at < :cutoff
    ORDER BY id LIMIT 500 FOR UPDATE SKIP LOCKED
  SQL
  DeleteCollectionItem = exec 'DELETE FROM collection_items WHERE id = :id'
  IncrementCollectionItemCount = exec <<~SQL
    UPDATE collections SET item_count = item_count + :delta WHERE id = :collection_id
  SQL
  CollectionItemMaxPosition = value 'SELECT COALESCE(MAX(position), 0) FROM collection_items WHERE collection_id = :collection_id'
  CollectionItemByAccount = one <<~SQL
    SELECT * FROM collection_items WHERE collection_id = :collection_id AND account_id = :account_id LIMIT 1
  SQL
end
