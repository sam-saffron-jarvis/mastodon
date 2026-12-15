# frozen_string_literal: true

module Relationships
  module Follows
    module Queries
      extend Qsql::Queries

      fragment :follow_columns, 'f.id, f.languages, f.notify, f.show_reblogs, f.uri, f.created_at, f.updated_at, f.account_id, f.target_account_id'

      fragment :follower_accounts, <<~SQL.squish
        FROM follows f JOIN accounts a ON a.id = f.account_id
        WHERE f.target_account_id = :account_id AND a.requested_deletion_at IS NULL
      SQL
      fragment :followed_accounts, <<~SQL.squish
        FROM follows f JOIN accounts a ON a.id = f.target_account_id
        WHERE f.account_id = :account_id AND a.requested_deletion_at IS NULL
      SQL
      FollowerCount = value 'SELECT count(*) {follower_accounts} /*local*/'
      FollowerCount.optional(:local, 'AND a.domain IS NULL')
      FollowingCount = value 'SELECT count(*) {followed_accounts}'
      FollowerBatch = many <<~SQL
        SELECT f.id AS follow_id, to_jsonb(a) - 'private_key' AS account_attributes
        {follower_accounts} /*local*/ /*before*/ ORDER BY f.id DESC LIMIT :limit
      SQL
      FollowerBatch.optional(:local, 'AND a.domain IS NULL')
                   .optional(:before, 'AND f.id < :before_id')
      FollowingBatch = many <<~SQL
        SELECT f.id AS follow_id, to_jsonb(a) - 'private_key' AS account_attributes
        {followed_accounts} /*before*/ ORDER BY f.id DESC LIMIT :limit
      SQL
      FollowingBatch.optional(:before, 'AND f.id < :before_id')
      LocalFollower = one <<~SQL
        SELECT to_jsonb(a) - 'private_key' AS account_attributes
        {follower_accounts} AND a.domain IS NULL /*available*/ ORDER BY f.id DESC LIMIT 1
      SQL
      LocalFollower.optional(:available, 'AND a.suspended_at IS NULL')
      MentionedFollowers = many <<~SQL
        SELECT to_jsonb(a) - 'private_key' AS account_attributes
        {follower_accounts} AND a.id = ANY(:ids::bigint[]) ORDER BY f.id DESC
      SQL
      FollowerUris = column <<~SQL
        SELECT a.uri {follower_accounts}
          AND (a.uri = :prefix OR starts_with(a.uri, :prefix || '/')) ORDER BY f.id DESC
      SQL
      ForFollowerDomains = many <<~SQL
        SELECT {follow_columns} FROM follows f JOIN accounts a ON a.id = f.account_id
        WHERE f.target_account_id = :account_id AND a.domain = ANY(:domains::varchar[]) ORDER BY f.id DESC
      SQL

      FollowerIdentities = many <<~SQL
        SELECT a.id, a.domain, a.username, a.uri, a.id_scheme
        FROM follows f JOIN accounts a ON a.id = f.account_id
        WHERE f.target_account_id = :account_id
      SQL
      Export = many <<~SQL
        SELECT a.username, a.domain, f.show_reblogs, f.notify, f.languages
        FROM follows f JOIN accounts a ON a.id = f.target_account_id
        WHERE f.account_id = :account_id ORDER BY f.id DESC
      SQL

      Find = one 'SELECT {follow_columns} FROM follows f WHERE f.id = :id'
      FindPair = one <<~SQL
        SELECT {follow_columns}
        FROM follows f
        WHERE f.account_id = :account_id AND f.target_account_id = :target_account_id
      SQL
      ExistsPair = value 'SELECT 1 AS one FROM follows WHERE account_id = :account_id AND target_account_id = :target_account_id /*except_id*/ LIMIT 1'
      ExistsPair.optional(:except_id, 'AND id <> :id')

      fragment :federated_follower_edges, <<~SQL
        FROM follows f WHERE f.target_account_id = :account_id AND f.account_id <> ALL(:excluded_ids::bigint[])
      SQL
      fragment :federated_following_edges, <<~SQL
        FROM follows f WHERE f.account_id = :account_id AND f.target_account_id <> ALL(:excluded_ids::bigint[])
      SQL
      FederatedFollowerCount = value 'SELECT count(*) {federated_follower_edges}'
      FederatedFollowingCount = value 'SELECT count(*) {federated_following_edges}'
      FederatedFollowerPage = column 'SELECT f.account_id {federated_follower_edges} ORDER BY f.id DESC LIMIT :limit OFFSET :offset'
      FederatedFollowingPage = column 'SELECT f.target_account_id {federated_following_edges} ORDER BY f.id DESC LIMIT :limit OFFSET :offset'

      FindOutgoingByUri = one 'SELECT {follow_columns} FROM follows f WHERE f.account_id = :account_id AND f.uri = :uri'
      FindIncomingByUri = one 'SELECT {follow_columns} FROM follows f WHERE f.target_account_id = :account_id AND f.uri = :uri'
      IncomingEdgeCount = value 'SELECT count(*) FROM follows WHERE target_account_id = :account_id'
      HasIncomingEdge = value 'SELECT EXISTS (SELECT 1 FROM follows WHERE target_account_id = :account_id)'
      FollowedAccountIds = column 'SELECT target_account_id FROM follows WHERE account_id = :account_id'
      FollowedIdsIn = column <<~SQL
        SELECT target_account_id FROM follows WHERE account_id = :account_id AND target_account_id = ANY(:ids::bigint[])
      SQL
      LanguagesForTargets = tuples <<~SQL
        SELECT target_account_id, languages FROM follows WHERE account_id = :account_id AND target_account_id = ANY(:ids::bigint[])
      SQL
      TargetsWithHiddenReblogs = column <<~SQL
        SELECT target_account_id FROM follows
        WHERE account_id = :account_id AND target_account_id = ANY(:ids::bigint[]) AND show_reblogs = FALSE
      SQL
      EdgesBetweenViewerAndTargets = tuples <<~SQL
        SELECT account_id, target_account_id FROM follows
        WHERE (account_id = :account_id AND target_account_id = ANY(:ids::bigint[]))
           OR (target_account_id = :account_id AND account_id = ANY(:ids::bigint[]))
      SQL
      HasIncomingEdgeFrom = value <<~SQL
        SELECT EXISTS (SELECT 1 FROM follows WHERE target_account_id = :account_id AND account_id = ANY(:ids::bigint[]))
      SQL
      SelectedIncomingBatch = many <<~SQL
        SELECT {follow_columns} FROM follows f
        WHERE f.target_account_id = :account_id AND f.account_id = ANY(:ids::bigint[])
          /*after*/ ORDER BY f.id LIMIT :limit
      SQL
      SelectedIncomingBatch.optional(:after, 'AND f.id > :after_id')

      Insert = one <<~SQL
        INSERT INTO follows (languages, notify, show_reblogs, uri, created_at, updated_at, account_id, target_account_id)
        VALUES (:languages::varchar[], :notify, :show_reblogs, :uri, :created_at, :updated_at, :account_id, :target_account_id)
        RETURNING id, created_at, updated_at
      SQL
      InsertWithId = one <<~SQL
        INSERT INTO follows (id, languages, notify, show_reblogs, uri, created_at, updated_at, account_id, target_account_id)
        VALUES (:id, :languages::varchar[], :notify, :show_reblogs, :uri, :created_at, :updated_at, :account_id, :target_account_id)
        RETURNING id, created_at, updated_at
      SQL
      UpdateAll = one <<~SQL
        UPDATE follows SET
          languages = CASE WHEN 'languages' = ANY(:changed::text[]) THEN :languages::varchar[] ELSE languages END,
          notify = CASE WHEN 'notify' = ANY(:changed::text[]) THEN :notify ELSE notify END,
          show_reblogs = CASE WHEN 'show_reblogs' = ANY(:changed::text[]) THEN :show_reblogs ELSE show_reblogs END,
          uri = CASE WHEN 'uri' = ANY(:changed::text[]) THEN :uri ELSE uri END,
          account_id = CASE WHEN 'account_id' = ANY(:changed::text[]) THEN :account_id ELSE account_id END,
          target_account_id = CASE WHEN 'target_account_id' = ANY(:changed::text[]) THEN :target_account_id ELSE target_account_id END,
          updated_at = :updated_at
        WHERE id = :id AND account_id = :original_account_id AND target_account_id = :original_target_account_id
        RETURNING id, updated_at
      SQL
      LockForRevocation = value <<~SQL
        SELECT id FROM follows WHERE id = :id AND account_id = :account_id AND target_account_id = :target_account_id
          AND uri IS NOT DISTINCT FROM :uri FOR UPDATE
      SQL
      Delete = exec 'DELETE FROM follows WHERE id = :id'
    end
  end
end
