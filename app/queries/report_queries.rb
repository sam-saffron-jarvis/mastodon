# frozen_string_literal: true

module ReportQueries
  extend Qsql::Queries

  COLUMNS = 'id, action_taken_at, category, comment, forwarded, rule_ids, status_ids, uri, created_at, updated_at, account_id, action_taken_by_account_id, application_id, assigned_account_id, target_account_id'
  ACTION_LOG_COLUMNS = 'id, account_id, action, human_identifier, permalink, recorded_changes, recorded_changes_format, route_param, target_type, target_id, moderation_subscription_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM reports WHERE id = :id LIMIT 1"
  Count = value 'SELECT COUNT(*) FROM reports'

  FiledBy = many "SELECT #{COLUMNS} FROM reports WHERE account_id = :account_id ORDER BY id ASC"
  Targeting = many "SELECT #{COLUMNS} FROM reports WHERE target_account_id = :account_id ORDER BY id ASC"
  FiledForPurge = many <<~SQL
    SELECT #{COLUMNS} FROM reports WHERE account_id = :account_id /*after*/ ORDER BY id ASC LIMIT :limit
  SQL
  FiledForPurge.optional(:after, 'AND id > :after_id')
  TargetingForPurge = many <<~SQL
    SELECT #{COLUMNS} FROM reports WHERE target_account_id = :account_id /*after*/ ORDER BY id ASC LIMIT :limit
  SQL
  TargetingForPurge.optional(:after, 'AND id > :after_id')

  CountFiled = value 'SELECT COUNT(*) FROM reports WHERE account_id = :account_id'
  CountTargeting = value 'SELECT COUNT(*) FROM reports WHERE target_account_id = :account_id'

  OpenForTarget = many <<~SQL
    SELECT #{COLUMNS} FROM reports WHERE target_account_id = :target_account_id AND action_taken_at IS NULL ORDER BY id ASC
  SQL
  AlreadyReported = value <<~SQL
    SELECT EXISTS (
      SELECT 1 FROM reports WHERE account_id = :reporter_id AND target_account_id = :target_account_id AND action_taken_at IS NULL
    )
  SQL
  HasOpenEvidence = value <<~SQL
    SELECT EXISTS (
      SELECT 1 FROM reports WHERE target_account_id = :target_account_id AND action_taken_at IS NULL AND :status_id::bigint = ANY(status_ids)
    )
  SQL
  OpenEvidenceIds = column <<~SQL
    SELECT DISTINCT evidence.id FROM reports CROSS JOIN LATERAL unnest(status_ids) AS evidence(id)
    WHERE target_account_id = :target_account_id AND action_taken_at IS NULL
  SQL

  ReportNotifications = many <<~SQL
    SELECT id, account_id, created_at, updated_at, filtered, from_account_id, activity_id, activity_type, group_key, type
    FROM notifications WHERE activity_type = 'Report' AND activity_id = :report_id ORDER BY id DESC
  SQL

  # Remote reports may be anonymized. A private status can be reported by
  # a follower's domain, and a mention grants access only to its own status.
  RemoteStatusIds = column <<~SQL
    SELECT s.id FROM statuses s
    WHERE s.account_id = :target_id AND s.id = ANY(:ids::bigint[])
      AND (s.visibility IN (0, 1)
        OR (s.visibility = 2 AND EXISTS (
          SELECT 1 FROM follows f JOIN accounts a ON a.id = f.account_id
          WHERE f.target_account_id = :target_id AND a.domain = :domain
        ))
        OR EXISTS (
          SELECT 1 FROM mentions m JOIN accounts a ON a.id = m.account_id
          WHERE m.status_id = s.id AND a.domain = :domain
        ))
    ORDER BY s.id DESC
  SQL

  ReplyInboxes = column <<~SQL
    SELECT DISTINCT COALESCE(NULLIF(a.shared_inbox_url, ''), a.inbox_url) AS inbox
    FROM statuses s JOIN accounts a ON a.id = s.in_reply_to_account_id
    WHERE s.id = ANY(:ids::bigint[]) AND s.deleted_at IS NULL
      AND a.domain = ANY(:domains::varchar[]) AND a.protocol = 1
  SQL

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM reports
    WHERE TRUE /*id*/ /*ids*/ /*not_id*/ /*account_id*/ /*account_ids*/ /*target_account_id*/ /*target_account_ids*/ /*unresolved*/ /*resolved*/
      /*category*/ /*any_status_id*/ /*merge_ids*/
      /*action_taken_at_gte*/ /*action_taken_at_lte*/ /*action_taken_at_lt*/
      /*created_at_gte*/ /*created_at_lte*/ /*created_at_lt*/
      /*id_lt*/ /*id_gt*/
      /*order_id_asc*/ /*order_id_desc*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:not_id, 'AND id <> :not_id')
    .optional(:account_id, 'AND account_id = :account_id')
    .optional(:account_ids, 'AND account_id = ANY(:account_ids::bigint[])')
    .optional(:target_account_id, 'AND target_account_id = :target_account_id')
    .optional(:target_account_ids, 'AND target_account_id = ANY(:target_account_ids::bigint[])')
    .optional(:unresolved, 'AND action_taken_at IS NULL')
    .optional(:resolved, 'AND action_taken_at IS NOT NULL')
    .optional(:category, 'AND category = :category')
    .optional(:any_status_id, 'AND :status_id::bigint = ANY(status_ids)')
    .optional(:merge_ids, 'AND id = ANY(:merge_ids::bigint[])')
    .optional(:action_taken_at_gte, 'AND action_taken_at >= :action_after')
    .optional(:action_taken_at_lte, 'AND action_taken_at <= :action_before')
    .optional(:action_taken_at_lt, 'AND action_taken_at < :action_before')
    .optional(:created_at_gte, 'AND created_at >= :created_after')
    .optional(:created_at_lte, 'AND created_at <= :created_before')
    .optional(:created_at_lt, 'AND created_at < :created_before')
    .optional(:id_lt, 'AND id < :before_id')
    .optional(:id_gt, 'AND id > :after_id')
    .optional(:order_id_asc, 'ORDER BY id ASC')
    .optional(:order_id_desc, 'ORDER BY id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')

  CountFiltered = value <<~SQL
    SELECT COUNT(*) FROM reports
    WHERE TRUE /*id*/ /*ids*/ /*not_id*/ /*account_id*/ /*account_ids*/ /*target_account_id*/ /*target_account_ids*/ /*unresolved*/ /*resolved*/
      /*category*/ /*any_status_id*/ /*merge_ids*/
      /*action_taken_at_gte*/ /*action_taken_at_lte*/ /*action_taken_at_lt*/
      /*created_at_gte*/ /*created_at_lte*/ /*created_at_lt*/
      /*id_lt*/ /*id_gt*/
  SQL
  CountFiltered.optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:not_id, 'AND id <> :not_id')
    .optional(:account_id, 'AND account_id = :account_id')
    .optional(:account_ids, 'AND account_id = ANY(:account_ids::bigint[])')
    .optional(:target_account_id, 'AND target_account_id = :target_account_id')
    .optional(:target_account_ids, 'AND target_account_id = ANY(:target_account_ids::bigint[])')
    .optional(:unresolved, 'AND action_taken_at IS NULL')
    .optional(:resolved, 'AND action_taken_at IS NOT NULL')
    .optional(:category, 'AND category = :category')
    .optional(:any_status_id, 'AND :status_id::bigint = ANY(status_ids)')
    .optional(:merge_ids, 'AND id = ANY(:merge_ids::bigint[])')
    .optional(:action_taken_at_gte, 'AND action_taken_at >= :action_after')
    .optional(:action_taken_at_lte, 'AND action_taken_at <= :action_before')
    .optional(:action_taken_at_lt, 'AND action_taken_at < :action_before')
    .optional(:created_at_gte, 'AND created_at >= :created_after')
    .optional(:created_at_lte, 'AND created_at <= :created_before')
    .optional(:created_at_lt, 'AND created_at < :created_before')
    .optional(:id_lt, 'AND id < :before_id')
    .optional(:id_gt, 'AND id > :after_id')

  Insert = one <<~SQL
    INSERT INTO reports (action_taken_at, category, comment, forwarded, rule_ids, status_ids, uri,
                         created_at, updated_at, account_id, action_taken_by_account_id, application_id,
                         assigned_account_id, target_account_id)
    VALUES (:action_taken_at, :category, :comment, :forwarded, CAST(:rule_ids AS bigint[]),
            CAST(:status_ids AS bigint[]), :uri, :created_at, :updated_at, :account_id,
            :action_taken_by_account_id, :application_id, :assigned_account_id, :target_account_id)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE reports SET action_taken_at = :action_taken_at, category = :category, comment = :comment,
      forwarded = :forwarded, rule_ids = CAST(:rule_ids AS bigint[]), status_ids = CAST(:status_ids AS bigint[]),
      uri = :uri, updated_at = :updated_at, account_id = :account_id,
      action_taken_by_account_id = :action_taken_by_account_id, application_id = :application_id,
      assigned_account_id = :assigned_account_id, target_account_id = :target_account_id
    WHERE id = :id
    RETURNING #{COLUMNS}
  SQL

  SetAssignment = one <<~SQL
    UPDATE reports SET assigned_account_id = :assigned_account_id, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  SetResolution = one <<~SQL
    UPDATE reports SET action_taken_at = :action_taken_at, action_taken_by_account_id = :action_taken_by_account_id,
      updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  SetReason = one <<~SQL
    UPDATE reports SET category = :category, rule_ids = :rule_ids::bigint[], updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  # Work on the stored evidence array under the UPDATE row lock, not a snapshot
  # from the form. Preserve first occurrence order when adding new evidence.
  AppendStatusEvidence = one <<~SQL
    UPDATE reports SET status_ids = ARRAY(
      SELECT evidence_id FROM unnest(reports.status_ids || :ids::bigint[]) WITH ORDINALITY AS evidence(evidence_id, sequence_no)
      GROUP BY evidence_id ORDER BY MIN(sequence_no)
    ), updated_at = :updated_at WHERE id = :id RETURNING #{COLUMNS}
  SQL

  RemoveStatusEvidence = one <<~SQL
    UPDATE reports SET status_ids = ARRAY(
      SELECT evidence_id FROM unnest(reports.status_ids) WITH ORDINALITY AS evidence(evidence_id, sequence_no)
      WHERE NOT (evidence_id = ANY(:ids::bigint[])) ORDER BY sequence_no
    ), updated_at = :updated_at WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM reports WHERE id = :id'
  Touch = exec 'UPDATE reports SET updated_at = :updated_at WHERE id = :id'

  fragment :review_queue, <<~SQL.squish
    FROM reports WHERE TRUE /*reporter*/ /*target*/ /*resolution*/
      /*target_domain*/ /*local_target*/ /*remote_target*/
  SQL

  ReviewQueueCount = value 'SELECT COUNT(*) {review_queue}'
  ReviewQueuePage = many <<~SQL
    SELECT #{COLUMNS} {review_queue} /*before*/ /*after*/
    /*order*/ LIMIT :limit /*offset*/
  SQL
  [ReviewQueueCount, ReviewQueuePage].each do |query|
    query.optional(:reporter, 'AND account_id = :reporter_id')
      .optional(:target, 'AND target_account_id = :target_id')
      .optional(:open, resolution: 'AND action_taken_at IS NULL')
      .optional(:closed, resolution: 'AND action_taken_at IS NOT NULL')
      .optional(:target_domain, 'AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = reports.target_account_id AND lower(a.domain) = lower(:domain))')
      .optional(:local_target, 'AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = reports.target_account_id AND a.domain IS NULL)')
      .optional(:remote_target, 'AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = reports.target_account_id AND a.domain IS NOT NULL)')
  end
  ReviewQueuePage.optional(:before, 'AND id < :before_id')
    .optional(:after, 'AND id > :after_id')
    .optional(:newest_first, order: 'ORDER BY id DESC')
    .optional(:oldest_first, order: 'ORDER BY id ASC')
    .optional(:offset, 'OFFSET :offset')

  fragment :media_total, <<~SQL.squish
    COALESCE(SUM(COALESCE(cardinality(s.ordered_media_attachment_ids), (
      SELECT COUNT(*) FROM media_attachments m WHERE m.status_id = s.id
    ))), 0)::bigint
  SQL

  QueueEvidenceCounts = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
    SELECT r.id,
           (SELECT COUNT(*) FROM collection_reports c WHERE c.report_id = r.id) AS collection_count,
           (SELECT {media_total} FROM statuses s WHERE s.id = ANY(r.status_ids)) AS media_count
    FROM reports r WHERE r.id = ANY(:ids::bigint[])
  SQL

  PendingCount = value 'SELECT COUNT(*) FROM reports WHERE action_taken_at IS NULL'
  OpenedCount = value 'SELECT COUNT(*) FROM reports WHERE created_at BETWEEN :start_at AND :end_at'
  ResolvedCount = value 'SELECT COUNT(*) FROM reports WHERE action_taken_at BETWEEN :start_at AND :end_at'

  ReportedCollections = many <<~SQL
    SELECT c.* FROM collection_reports r JOIN collections c ON c.id = r.collection_id
    WHERE r.report_id = :report_id ORDER BY r.id ASC
  SQL

  OwnedCollectionIds = column <<~SQL
    SELECT id FROM collections WHERE account_id = :account_id AND id = ANY(:ids::bigint[])
    ORDER BY id DESC
  SQL

  # Moderators must still be able to inspect preserved statuses, including
  # private posts and soft-deleted evidence. Access is checked on the report.
  EvidenceStatuses = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.* FROM statuses s WHERE s.id = ANY(:ids::bigint[])
    ORDER BY s.id DESC
  SQL

  EvidenceForReview = many(<<~SQL).skip_if_empty(:ids)
    SELECT to_jsonb(s) AS status, to_jsonb(author) - 'private_key' AS author,
           CASE WHEN app.id IS NOT NULL THEN jsonb_build_object('id', app.id, 'name', app.name, 'website', app.website) END AS application,
           to_jsonb(card_link) AS card_link, to_jsonb(card) AS card,
           (SELECT jsonb_agg(m ORDER BY m.id) FROM media_attachments m WHERE m.status_id = s.id) AS media
    FROM statuses s
    JOIN accounts author ON author.id = s.account_id
    LEFT JOIN oauth_applications app ON app.id = s.application_id
    LEFT JOIN LATERAL (
      SELECT * FROM preview_cards_statuses WHERE status_id = s.id LIMIT 1
    ) card_link ON TRUE
    LEFT JOIN preview_cards card ON card.id = card_link.preview_card_id
    WHERE s.id = ANY(:ids::bigint[])
    ORDER BY s.id DESC
  SQL

  EvidenceMediaCount = value <<~SQL
    SELECT {media_total} FROM statuses s WHERE s.id = ANY(:ids::bigint[])
  SQL

  HasUnresolvedSibling = value <<~SQL
    SELECT EXISTS (
      SELECT 1 FROM reports WHERE target_account_id = :target_account_id
        AND id IS DISTINCT FROM :id::bigint AND action_taken_at IS NULL
    )
  SQL

  History = many <<~SQL
    SELECT #{ACTION_LOG_COLUMNS.split(', ').map { |c| "a.#{c}" }.join(', ')}
    FROM admin_action_logs a
    WHERE (a.target_type = 'Report' AND a.target_id = :report_id)
       OR (a.target_type = 'Account' AND a.target_id = :target_account_id)
       OR (a.target_type = 'Status' AND a.target_id = ANY(:status_ids::bigint[]))
       OR (a.target_type = 'AccountWarning' AND a.target_id IN (SELECT w.id FROM account_warnings w WHERE w.report_id = :report_id))
    ORDER BY a.id DESC
  SQL

end
