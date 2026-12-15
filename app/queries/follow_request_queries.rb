# frozen_string_literal: true

module FollowRequestQueries
  extend Qsql::Queries

  # These queries also load under the standalone qsql CLI.
  # rubocop:disable Rails/SquishedSQLHeredocs
  fragment :fields, 'id, account_id, target_account_id, show_reblogs, notify, languages, uri'

  ById = one 'SELECT {fields} FROM follow_requests WHERE id = :id'
  ByPair = one 'SELECT {fields} FROM follow_requests WHERE account_id = :account_id AND target_account_id = :target_account_id /*locked*/'
  ByPair.optional(:locked, 'FOR UPDATE')
  ByUri = one <<~SQL
    SELECT {fields} FROM follow_requests WHERE uri IS NOT DISTINCT FROM :uri /*sender*/ /*recipient*/ LIMIT 1
  SQL
  ByUri.optional(:sender, 'AND account_id = :account_id').optional(:recipient, 'AND target_account_id = :target_account_id')

  Exists = value 'SELECT EXISTS (SELECT 1 FROM follow_requests WHERE account_id = :account_id AND target_account_id = :target_account_id)'

  Outgoing = many <<~SQL
    SELECT {fields} FROM follow_requests WHERE account_id = :account_id AND target_account_id = ANY(:target_ids::bigint[])
  SQL
  Incoming = many <<~SQL
    SELECT {fields} FROM follow_requests WHERE target_account_id = :target_account_id /*senders*/
  SQL
  Incoming.optional(:senders, 'AND account_id = ANY(:account_ids::bigint[])')

  EligibleSenders = many <<~SQL
    SELECT r.account_id, r.target_account_id
    FROM follow_requests r JOIN accounts a ON a.id = r.account_id
    WHERE r.target_account_id = :target_account_id AND a.silenced_at IS NULL
  SQL

  BatchOutgoing = many 'SELECT {fields} FROM follow_requests WHERE account_id = :account_id AND id > :after_id ORDER BY id LIMIT 1000'
  BatchIncoming = many 'SELECT {fields} FROM follow_requests WHERE target_account_id = :account_id AND id > :after_id ORDER BY id LIMIT 1000'

  ForDomain = many <<~SQL
    SELECT r.id, r.account_id, r.target_account_id, r.show_reblogs, r.notify, r.languages, r.uri
    FROM follow_requests r JOIN accounts a ON a.id = r.account_id
    WHERE r.target_account_id = :target_account_id AND a.domain IS NOT DISTINCT FROM :domain AND r.id > :after_id
    ORDER BY r.id LIMIT 1000
  SQL

  ForMove = many <<~SQL
    SELECT r.id, r.account_id, r.target_account_id, r.show_reblogs, r.notify, r.languages, r.uri
    FROM follow_requests r JOIN follows f ON f.account_id = r.account_id
    WHERE r.target_account_id = :target_account_id AND f.target_account_id = :previous_target_id AND r.id > :after_id
    ORDER BY r.id LIMIT 1000
  SQL

  Insert = one <<~SQL
    INSERT INTO follow_requests (account_id, target_account_id, show_reblogs, notify, languages, uri, created_at, updated_at)
    VALUES (:account_id, :target_account_id, :show_reblogs, :notify, :languages, :uri, :now, :now)
    RETURNING {fields}
  SQL

  UpdateOptions = one <<~SQL
    UPDATE follow_requests SET updated_at = :now,
      show_reblogs = CASE WHEN 'show_reblogs' = ANY(:changed::text[]) THEN :show_reblogs ELSE show_reblogs END,
      notify = CASE WHEN 'notify' = ANY(:changed::text[]) THEN :notify ELSE notify END,
      languages = CASE WHEN 'languages' = ANY(:changed::text[]) THEN :languages::varchar[] ELSE languages END,
      uri = CASE WHEN 'uri' = ANY(:changed::text[]) THEN :uri ELSE uri END
    WHERE id = :id AND account_id = :account_id AND target_account_id = :target_account_id
    RETURNING {fields}
  SQL

  LockForAuthorization = one <<~SQL
    SELECT {fields} FROM follow_requests
    WHERE id = :id AND account_id = :account_id AND target_account_id = :target_account_id
      AND uri IS NOT DISTINCT FROM :uri
    FOR UPDATE
  SQL

  Delete = exec <<~SQL
    DELETE FROM follow_requests WHERE id = :id AND account_id = :account_id AND target_account_id = :target_account_id
      AND uri IS NOT DISTINCT FROM :uri
  SQL
  PurgeIds = column <<~SQL.squish
    SELECT id FROM follow_requests WHERE account_id = :account_id
    /*after*/ ORDER BY id LIMIT 1000
  SQL
  PurgeIds.optional(:after, 'AND id > :after_id')
  DeleteOutgoing = exec 'DELETE FROM follow_requests WHERE account_id = :account_id AND id = ANY(:ids::bigint[])'

  TransferListMemberships = exec 'UPDATE list_accounts SET follow_request_id = NULL, follow_id = :follow_id WHERE follow_request_id = :id'
  AffectedLists = column 'SELECT l.id FROM lists l JOIN list_accounts la ON la.list_id = l.id WHERE l.account_id = :account_id AND la.account_id = :target_account_id'

  ReassignOutgoing = value 'UPDATE follow_requests SET updated_at = :now, account_id = :account_id WHERE id = :id AND account_id = :previous_id RETURNING id'
  ReassignIncoming = value 'UPDATE follow_requests SET updated_at = :now, target_account_id = :account_id WHERE id = :id AND target_account_id = :previous_id RETURNING id'
  # rubocop:enable Rails/SquishedSQLHeredocs
end
