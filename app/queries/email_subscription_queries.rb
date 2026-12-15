# frozen_string_literal: true

module EmailSubscriptionQueries
  extend Qsql::Queries

  COLUMNS = 'id, account_id, confirmation_token, confirmed_at, email, locale, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM email_subscriptions WHERE id = :id LIMIT 1"
  FindByToken = one "SELECT #{COLUMNS} FROM email_subscriptions WHERE confirmation_token = :confirmation_token ORDER BY id ASC LIMIT 1"
  Count = value 'SELECT COUNT(*) FROM email_subscriptions'

  AdminAccountsWithSubscribers = many <<~SQL
    SELECT to_jsonb(a) - 'private_key' AS account_attributes, to_jsonb(u) AS user_attributes,
           subscriptions.subscriber_count
    FROM accounts a
    JOIN (SELECT account_id, count(*) AS subscriber_count FROM email_subscriptions GROUP BY account_id) subscriptions
      ON subscriptions.account_id = a.id
    LEFT JOIN LATERAL (SELECT * FROM users WHERE account_id = a.id ORDER BY id LIMIT 1) u ON TRUE
    WHERE a.domain IS NULL ORDER BY a.id
  SQL
  CountForAccount = value 'SELECT count(*) AS count FROM email_subscriptions WHERE account_id = :account_id'
  AdminPageForAccount = many <<~SQL
    SELECT #{COLUMNS} FROM email_subscriptions WHERE account_id = :account_id
    ORDER BY id ASC LIMIT :limit OFFSET :offset
  SQL

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM email_subscriptions
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*account_ids*/ /*confirmed*/ /*unconfirmed*/ /*token*/
      /*created_at_gte*/ /*created_at_lte*/ /*created_at_lt*/ /*order_id_asc*/ /*order_id_desc*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND account_id = :account_id')
    .optional(:account_ids, 'AND account_id = ANY(:account_ids::bigint[])')
    .optional(:confirmed, 'AND confirmed_at IS NOT NULL')
    .optional(:unconfirmed, 'AND confirmed_at IS NULL')
    .optional(:token, 'AND confirmation_token = :confirmation_token')
    .optional(:created_at_gte, 'AND created_at >= :created_after')
    .optional(:created_at_lte, 'AND created_at <= :created_before')
    .optional(:created_at_lt, 'AND created_at < :created_before')
    .optional(:order_id_asc, 'ORDER BY id ASC')
    .optional(:order_id_desc, 'ORDER BY id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')

  ExistsByAccountAndEmail = value 'SELECT 1 AS one FROM email_subscriptions WHERE account_id = :account_id AND email = :email LIMIT 1'
  ExistsByAccountAndEmailExcept = value 'SELECT 1 AS one FROM email_subscriptions WHERE account_id = :account_id AND email = :email AND id <> :except_id LIMIT 1'

  Insert = one <<~SQL
    INSERT INTO email_subscriptions (account_id, confirmation_token, confirmed_at, email, locale, created_at, updated_at)
    VALUES (:account_id, :confirmation_token, :confirmed_at, :email, :locale, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Confirm = one <<~SQL
    UPDATE email_subscriptions SET confirmed_at = :now, updated_at = :now
    WHERE id = :id AND confirmed_at IS NULL
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM email_subscriptions WHERE id = :id'
  DeleteByIds = exec 'DELETE FROM email_subscriptions WHERE id = ANY(:ids::bigint[])'
  DeleteAll = exec 'DELETE FROM email_subscriptions'
end
