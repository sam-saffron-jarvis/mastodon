# frozen_string_literal: true

# Shared account lookups and record persistence.
module AccountQueries
  extend Qsql::Queries

  fragment :account_json, "to_jsonb(a) - 'private_key' AS account_attributes"

  Find = one <<~SQL.squish
    SELECT {account_json} FROM accounts a WHERE a.id = :id /*local*/ /*not_deleted*/ /*unsuspended*/ LIMIT 1
  SQL
  Find.optional(:local, 'AND a.domain IS NULL')
      .optional(:not_deleted, 'AND a.requested_deletion_at IS NULL')
      .optional(:unsuspended, 'AND a.suspended_at IS NULL')

  FindMany = many <<~SQL.squish
    SELECT {account_json} FROM accounts a WHERE a.id = ANY(:ids::bigint[])
  SQL

  WithUserAndStatForIds = many <<~SQL.squish
    SELECT {account_json}, to_jsonb(u) AS user_attributes, to_jsonb(s) AS stat_attributes
    FROM accounts a
    LEFT JOIN users u ON u.account_id = a.id
    LEFT JOIN account_stats s ON s.account_id = a.id
    WHERE a.id = ANY(:ids::bigint[])
  SQL

  FindByUri = one <<~SQL.squish
    SELECT {account_json} FROM accounts a WHERE a.uri = :uri LIMIT 1
  SQL

  SharingUri = many <<~SQL
    SELECT {account_json} FROM accounts a WHERE a.uri = :uri ORDER BY a.id
  SQL

  LocalRecipients = many <<~SQL
    SELECT {account_json} FROM accounts a
    WHERE a.domain IS NULL AND (lower(a.username) = ANY(:usernames::text[]) OR a.id = ANY(:ids::bigint[]))
    ORDER BY (lower(a.username) = ANY(:usernames::text[])) DESC, a.id
  SQL

  LocalReplyTarget = value <<~SQL
    SELECT 1 AS one FROM accounts WHERE domain IS NULL AND id = ANY(:ids::bigint[]) LIMIT 1
  SQL

  ExistsByUri = value <<~SQL.squish
    SELECT 1 AS one FROM accounts WHERE uri = :uri LIMIT 1
  SQL

  ExistsByUriExcept = value <<~SQL.squish
    SELECT 1 AS one FROM accounts WHERE uri = :uri AND id <> :id LIMIT 1
  SQL

  ExistsByUsernameAndDomain = value <<~SQL.squish
    SELECT 1 AS one FROM accounts
    WHERE lower(username) = lower(:username) /*domain*/ /*except_id*/ LIMIT 1
  SQL
  ExistsByUsernameAndDomain.optional(:local, domain: 'AND domain IS NULL')
    .optional(:remote, domain: 'AND lower(domain) = lower(:domain)')
    .optional(:except_id, 'AND id <> :id')

  # Account.find_local / find_remote / UniqueUsernameValidator ordering.
  ByUsernameAndDomain = one <<~SQL.squish
    SELECT {account_json} FROM accounts a
    WHERE lower(a.username) = lower(:username) /*domain*/
    ORDER BY a.id ASC LIMIT 1
  SQL
  ByUsernameAndDomain.optional(:local, domain: 'AND a.domain IS NULL')
    .optional(:remote, domain: 'AND lower(a.domain) = lower(:domain)')

  ByOwnerEmail = one <<~SQL.squish
    SELECT {account_json} FROM accounts a JOIN users u ON a.id = u.account_id
    WHERE u.email = :email LIMIT 1
  SQL

  Blocking = many <<~SQL.squish
    SELECT {account_json}
    FROM blocks b JOIN accounts a ON a.id = b.target_account_id
    WHERE b.account_id = :account_id ORDER BY b.id DESC
  SQL

  Muting = many <<~SQL.squish
    SELECT {account_json}
    FROM mutes m JOIN accounts a ON a.id = m.target_account_id
    WHERE m.account_id = :account_id ORDER BY m.id DESC
  SQL

  Tags = many <<~SQL.squish
    SELECT t.* FROM tags t JOIN accounts_tags at ON at.tag_id = t.id
    WHERE at.account_id = :account_id
  SQL

  Exists = value 'SELECT 1 AS one FROM accounts WHERE id = :id LIMIT 1'
  DomainPresent = value 'SELECT 1 AS one FROM accounts WHERE lower(domain) = lower(:domain) LIMIT 1'
  Reviewed = many 'SELECT {account_json} FROM accounts a WHERE a.reviewed_at IS NOT NULL'
  Unreviewed = many 'SELECT {account_json} FROM accounts a WHERE a.reviewed_at IS NULL'
  AnyNonInternal = value 'SELECT 1 AS one FROM accounts WHERE id >= 1 LIMIT 1'
  SingleUserOwner = one <<~SQL
    SELECT {account_json} FROM accounts a
    WHERE a.id >= 1 AND a.domain IS NULL AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
    ORDER BY a.id LIMIT 1
  SQL
  Count = value 'SELECT count(*) FROM accounts'

  Inboxes = column <<~SQL.squish
    SELECT DISTINCT coalesce(nullif(accounts.shared_inbox_url, ''), accounts.inbox_url) AS preferred_inbox_url
    FROM accounts WHERE accounts.protocol = 1
  SQL

  Delete = exec 'DELETE FROM accounts WHERE id = :id'
end
