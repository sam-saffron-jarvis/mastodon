module AccountWarningQueries
  extend Qsql::Queries

  Count = value 'SELECT count(*) FROM account_warnings'
  Find = one 'SELECT to_jsonb(w) AS attributes FROM account_warnings w WHERE w.id = :id LIMIT 1'
  FindForTarget = one <<~SQL
    SELECT to_jsonb(w) AS attributes FROM account_warnings w WHERE w.id = :id AND w.target_account_id = :target_account_id
  SQL
  Latest = one 'SELECT to_jsonb(w) AS attributes FROM account_warnings w ORDER BY w.id DESC LIMIT 1'
  ExistsForTarget = value 'SELECT EXISTS (SELECT 1 FROM account_warnings WHERE target_account_id = :target_account_id)'

  ReviewForTarget = many <<~SQL
    SELECT to_jsonb(w) AS warning, to_jsonb(a) - 'private_key' AS actor, to_jsonb(p) AS appeal
    FROM account_warnings w
    LEFT JOIN accounts a ON a.id = w.account_id
    LEFT JOIN appeals p ON p.account_warning_id = w.id
    WHERE w.target_account_id = :target_account_id /*recent*/ /*custom*/ ORDER BY w.id DESC
  SQL
  ReviewForTarget.optional(:recent, 'AND w.created_at >= :since')
    .optional(:custom, "AND w.text <> ''")

  ForAppealPage = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
    SELECT w.id, to_jsonb(w) AS attributes FROM account_warnings w WHERE w.id = ANY(:ids::bigint[])
  SQL

  Collection = many <<~SQL
    SELECT to_jsonb(w) AS attributes FROM account_warnings w
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*target_account_id*/ /*report_id*/ /*custom*/
      /*recent*/ /*created_at_gte*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND w.id = :id')
    .optional(:ids, 'AND w.id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND w.account_id = :account_id')
    .optional(:target_account_id, 'AND w.target_account_id = :target_account_id')
    .optional(:report_id, 'AND w.report_id = :report_id')
    .optional(:custom, "AND w.text <> ''")
    .optional(:recent, 'AND w.created_at >= :since')
    .optional(:created_at_gte, 'AND w.created_at >= :since')
    .optional(:latest, order: 'ORDER BY w.id DESC')
    .optional(:chronological, order: 'ORDER BY w.id ASC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Insert = one <<~SQL
    INSERT INTO account_warnings (action, include_rule_violations, overruled_at, status_ids, text, created_at, updated_at, account_id, report_id, target_account_id)
    VALUES (:action_value, :include_rule_violations, :overruled_at, :status_ids::varchar[], :text, :created_at, :updated_at, :account_id, :report_id, :target_account_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO account_warnings (id, action, include_rule_violations, overruled_at, status_ids, text, created_at, updated_at, account_id, report_id, target_account_id)
    VALUES (:id, :action_value, :include_rule_violations, :overruled_at, :status_ids::varchar[], :text, :created_at, :updated_at, :account_id, :report_id, :target_account_id)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE account_warnings SET action = :action_value, include_rule_violations = :include_rule_violations,
      overruled_at = :overruled_at, status_ids = :status_ids::varchar[], text = :text,
      updated_at = :updated_at, account_id = :account_id, report_id = :report_id, target_account_id = :target_account_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  Overrule = exec 'UPDATE account_warnings SET overruled_at = :now, updated_at = :now WHERE id = :id'
  Delete = exec 'DELETE FROM account_warnings WHERE id = :id'
end
