# frozen_string_literal: true

module EmailSubscriptionQueries
  extend Qsql::Queries

  COLUMNS = 'id, account_id, confirmation_token, confirmed_at, email, locale, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM email_subscriptions WHERE id = :id LIMIT 1"
  FindByToken = one "SELECT #{COLUMNS} FROM email_subscriptions WHERE confirmation_token = :confirmation_token ORDER BY id ASC LIMIT 1"
  Latest = one "SELECT #{COLUMNS} FROM email_subscriptions ORDER BY id DESC LIMIT 1"
  LargestId = value 'SELECT id FROM email_subscriptions ORDER BY id DESC LIMIT 1'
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

  fragment :confirmed_owner, 'FROM email_subscriptions WHERE account_id = :account_id AND confirmed_at IS NOT NULL'
  HasConfirmed = value 'SELECT 1 AS present {confirmed_owner} LIMIT 1'
  ConfirmedCount = value 'SELECT count(*) {confirmed_owner}'

  ConfirmedIds = column <<~SQL
    SELECT id {confirmed_owner}
    /*after*/
    ORDER BY id LIMIT :limit
  SQL

  ConfirmedIds.optional(:after, 'AND id > :after_id')

  fragment :expired, 'confirmed_at IS NULL AND created_at <= :cutoff'
  ExpiredIds = column <<~SQL
    SELECT id FROM email_subscriptions WHERE {expired}
    /*after*/
    ORDER BY id LIMIT :limit
  SQL

  ExpiredIds.optional(:after, 'AND id > :after_id')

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
  # Confirmation can commit after the scheduler reads the candidate IDs.
  DeleteByIds = exec 'DELETE FROM email_subscriptions WHERE id = ANY(:ids::bigint[]) AND {expired}'
  DeleteAll = exec <<~SQL
    DELETE FROM email_subscriptions WHERE id IN (
      SELECT id FROM email_subscriptions WHERE id <= :last_id ORDER BY id LIMIT :limit
    )
  SQL
end
