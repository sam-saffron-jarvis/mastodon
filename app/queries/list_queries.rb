# frozen_string_literal: true

# Every list/membership statement used by the native list model. Reads lease the
# current ApplicationRecord connection so role switching and an open Rails
# transaction stay authoritative.
module ListQueries
  extend Qsql::Queries

  Owned = many(<<~SQL.squish)
    SELECT l.* FROM lists l WHERE l.account_id = :account_id
  SQL

  # The index renders these four fields without hydrating mutable lists.
  OwnedSummaries = many(<<~SQL.squish).row do
    SELECT l.id, l.title, l.replies_policy AS replies_policy_code, l.exclusive
    FROM lists l WHERE l.account_id = :account_id
  SQL
    alias_method :read_attribute_for_serialization, :public_send

    def self.model_name
      Lists::List.model_name
    end

    def replies_policy
      Lists::List::REPLIES_POLICIES.key(replies_policy_code)
    end
  end

  OwnedById = one(<<~SQL.squish)
    SELECT l.* FROM lists l WHERE l.account_id = :account_id AND l.id = :id
  SQL

  FindById = one(<<~SQL.squish)
    SELECT l.* FROM lists l WHERE l.id = :id
  SQL

  OwnedIds = column(<<~SQL.squish)
    SELECT l.id FROM lists l WHERE l.account_id = :account_id ORDER BY l.id
  SQL

  OwnedCount = value(<<~SQL.squish)
    SELECT COUNT(*) FROM lists WHERE account_id = :account_id
  SQL

  CountWithTitle = value(<<~SQL.squish)
    SELECT COUNT(*) FROM lists WHERE title = :title
  SQL

  OwnedByTitle = one(<<~SQL.squish)
    SELECT l.* FROM lists l
    WHERE l.account_id = :account_id AND l.title IS NOT DISTINCT FROM :title
    LIMIT 1
  SQL

  # Stock where.not(title: titles) handles nil with IS NULL. Titles are NOT
  # NULL, so ignore nil array elements instead of poisoning the comparisons.
  OwnedIdsExceptTitles = column(<<~SQL.squish)
    SELECT l.id FROM lists l
    WHERE l.account_id = :account_id AND l.title <> ALL(array_remove(:titles::varchar[], NULL))
    ORDER BY l.id
  SQL

  MembershipTarget = one <<~SQL
    SELECT id, suspended_at FROM accounts WHERE id = :id AND requested_deletion_at IS NULL
  SQL

  # The stock account-lists endpoint: lists containing the target account, owned
  # by the viewer. No sort and no follow filter (pending memberships count too).
  OwnedWithMember = many(<<~SQL.squish)
    SELECT l.* FROM lists l
    INNER JOIN list_accounts la ON la.list_id = l.id
    WHERE l.account_id = :account_id AND la.account_id = :target_id
  SQL

  OwnedIdsWithMember = column(<<~SQL.squish)
    SELECT l.id FROM lists l
    INNER JOIN list_accounts la ON la.list_id = l.id
    WHERE l.account_id = :account_id AND la.account_id = :target_id
  SQL

  # Select Accounts in the membership query rather than fetching them again
  # by ID. Visibility is applied before the limit, like the stock association.
  fragment :members, <<~SQL.squish
    SELECT to_jsonb(a) - 'private_key' AS account_attributes,
           to_jsonb(stats) AS stat_attributes, to_jsonb(owner) AS owner_attributes
    FROM accounts a
    INNER JOIN list_accounts m ON m.account_id = a.id
    LEFT JOIN account_stats stats ON stats.account_id = a.id
    LEFT JOIN LATERAL (
      SELECT id, account_id, role_id, settings FROM users WHERE account_id = a.id ORDER BY id LIMIT 1
    ) owner ON a.domain IS NULL
    WHERE m.list_id = :list_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
  SQL

  MemberPage = many(<<~SQL.squish)
    {members} /*before*/ /*after*/
    ORDER BY a.id DESC
    LIMIT :limit
  SQL
  MemberPage
    .optional(:before, 'AND a.id < :max_id')
    .optional(:after, 'AND a.id > :since_id')

  # The unlimited stock arm has no order and no limit.
  Members = many('{members}')

  ActiveMemberIds = column(<<~SQL.squish)
    SELECT la.account_id FROM list_accounts la
    WHERE la.list_id = :list_id AND la.follow_id IS NOT NULL
  SQL

  ActiveMemberIdsForAccounts = column(<<~SQL.squish)
    SELECT la.account_id FROM list_accounts la
    WHERE la.list_id = :list_id AND la.account_id = ANY(:account_ids::bigint[])
      AND la.follow_id IS NOT NULL
  SQL

  MemberAccountIds = column(<<~SQL.squish)
    SELECT la.account_id FROM list_accounts la WHERE la.list_id = :list_id
  SQL

  MembershipExists = value(<<~SQL.squish)
    SELECT 1 AS one FROM list_accounts WHERE list_id = :list_id AND account_id = :account_id LIMIT 1
  SQL

  MembershipExistsForAccountTitle = value(<<~SQL.squish)
    SELECT 1 AS one FROM list_accounts la
    INNER JOIN lists l ON l.id = la.list_id
    WHERE la.account_id = :account_id AND l.title = :title
    LIMIT 1
  SQL

  MembershipTaken = value(<<~SQL.squish)
    SELECT 1 AS one FROM list_accounts
    WHERE list_id = :list_id AND account_id = :account_id AND id IS DISTINCT FROM :id
    LIMIT 1
  SQL

  MembershipExistsById = value(<<~SQL.squish)
    SELECT 1 AS one FROM list_accounts WHERE id = :id LIMIT 1
  SQL

  MembershipById = one(<<~SQL.squish)
    SELECT la.id, la.list_id, la.account_id, la.follow_id, la.follow_request_id
    FROM list_accounts la WHERE la.id = :id
  SQL

  MembershipRepliesForList = column(<<~SQL.squish)
    SELECT la.account_id FROM list_accounts la
    WHERE la.list_id = :list_id AND la.account_id = ANY(:account_ids::bigint[])
  SQL

  MembershipRepliesForExclusiveLists = column(<<~SQL.squish)
    SELECT la.account_id
    FROM list_accounts la
    INNER JOIN lists l ON l.id = la.list_id
    WHERE l.account_id = :account_id AND l.exclusive AND la.account_id = ANY(:account_ids::bigint[])
  SQL

  InsertList = one(<<~SQL.squish)
    INSERT INTO lists (account_id, title, replies_policy, exclusive, created_at, updated_at)
    VALUES (:account_id, :title, :replies_policy, :exclusive, :now, :now)
    RETURNING *
  SQL

  UpdateList = one(<<~SQL.squish)
    UPDATE lists
    SET updated_at = :now /*title*/ /*replies_policy*/ /*exclusive*/
    WHERE id = :list_id AND account_id = :account_id
    RETURNING *
  SQL
  UpdateList
    .optional(:title, ', title = :title')
    .optional(:replies_policy, ', replies_policy = :replies_policy')
    .optional(:exclusive, ', exclusive = :exclusive')

  LockOwnedId = value(<<~SQL.squish)
    SELECT id FROM lists WHERE id = :id AND account_id = :account_id FOR UPDATE
  SQL

  MembershipIdsForList = column(<<~SQL.squish)
    SELECT id FROM list_accounts WHERE list_id = :list_id
  SQL

  DeleteMembershipById = exec(<<~SQL.squish)
    DELETE FROM list_accounts WHERE id = :id
  SQL

  DeleteMembershipsForList = exec(<<~SQL.squish)
    DELETE FROM list_accounts WHERE list_id = :list_id
  SQL

  DeleteMembershipsForListAccounts = exec(<<~SQL.squish)
    DELETE FROM list_accounts
    WHERE list_id = :list_id AND account_id = ANY(:account_ids::bigint[])
  SQL

  PURGE_BATCH_SIZE = 1_000
  fragment :purge_batch_size, PURGE_BATCH_SIZE.to_s

  PurgeMembershipIds = column(<<~SQL.squish)
    SELECT id FROM list_accounts WHERE account_id = :account_id /*after*/ ORDER BY id LIMIT {purge_batch_size}
  SQL
  PurgeMembershipIds.optional(:after, 'AND id > :after_id')

  PurgeMembershipBatch = exec(<<~SQL.squish)
    DELETE FROM list_accounts WHERE account_id = :account_id AND id = ANY(:ids::bigint[])
  SQL

  PurgeOwnedIds = column(<<~SQL.squish)
    SELECT id FROM lists WHERE account_id = :account_id /*after*/ ORDER BY id LIMIT {purge_batch_size}
  SQL
  PurgeOwnedIds.optional(:after, 'AND id > :after_id')

  PurgeOwnedBatch = exec(<<~SQL.squish)
    DELETE FROM lists WHERE account_id = :account_id AND id = ANY(:ids::bigint[])
  SQL

  PurgeFeedIds = column(<<~SQL.squish)
    SELECT id FROM lists WHERE account_id = :account_id
  SQL

  DeleteMembershipsForOwnedLists = exec(<<~SQL.squish)
    DELETE FROM list_accounts
    WHERE list_id IN (SELECT id FROM lists WHERE account_id = :account_id)
  SQL

  DeleteList = exec(<<~SQL.squish)
    DELETE FROM lists WHERE id = :list_id AND account_id = :account_id
  SQL

  InsertMembership = value(<<~SQL.squish)
    INSERT INTO list_accounts (list_id, account_id, follow_id, follow_request_id)
    VALUES (:list_id, :account_id, :follow_id, :follow_request_id)
    RETURNING id
  SQL

  AllMemberships = many(<<~SQL.squish)
    SELECT la.id, la.list_id, la.account_id, la.follow_id, la.follow_request_id
    FROM list_accounts la ORDER BY la.id
  SQL

  MembershipRowsForList = many(<<~SQL.squish)
    SELECT la.id, la.list_id, la.account_id, la.follow_id, la.follow_request_id
    FROM list_accounts la WHERE la.list_id = :list_id
  SQL

  MembershipRowsForAccount = many(<<~SQL.squish)
    SELECT la.id, la.list_id, la.account_id, la.follow_id, la.follow_request_id
    FROM list_accounts la WHERE la.account_id = :account_id ORDER BY la.id
  SQL

  # One query for the follow -> (membership, list) rows that stock loads with
  # includes(:list). find_each ordering is by the membership primary key.
  MembershipsWithListsForFollowIds = many(<<~SQL.squish)
    SELECT la.id AS membership_id, la.list_id AS membership_list_id,
           la.account_id AS membership_account_id, la.follow_id AS membership_follow_id,
           la.follow_request_id AS membership_follow_request_id,
           l.id, l.account_id, l.title, l.replies_policy, l.exclusive, l.created_at, l.updated_at
    FROM list_accounts la
    INNER JOIN lists l ON l.id = la.list_id
    WHERE la.follow_id = ANY(:follow_ids::bigint[])
    ORDER BY la.id
  SQL

  UpdateFollowRequestMemberships = exec(<<~SQL.squish)
    UPDATE list_accounts SET follow_request_id = NULL, follow_id = :follow_id
    WHERE follow_request_id = :follow_request_id
  SQL

  ReassignMembershipAccount = exec(<<~SQL.squish)
    UPDATE list_accounts SET account_id = :account_id WHERE id = :id
  SQL

  ReassignMembershipsForFollows = exec(<<~SQL.squish)
    UPDATE list_accounts SET account_id = :account_id
    WHERE follow_id = ANY(:follow_ids::bigint[])
  SQL

  # Exact stock relation: membership of the account, active follow or self-owned,
  # limited to owners whose user signed in within User::ACTIVE_DURATION.
  LocalDistribution = many(<<~SQL.squish)
    SELECT l.*
    FROM lists l
    INNER JOIN list_accounts la ON la.list_id = l.id
    INNER JOIN accounts a ON a.id = l.account_id
    INNER JOIN users u ON u.account_id = a.id
    WHERE la.account_id = :account_id
      AND (la.follow_id IS NOT NULL OR l.account_id = :account_id)
      AND u.current_sign_in_at >= :active_since
    ORDER BY l.id
  SQL

  LocalDistributionIds = column(<<~SQL.squish)
    SELECT l.id
    FROM lists l
    INNER JOIN list_accounts la ON la.list_id = l.id
    INNER JOIN accounts a ON a.id = l.account_id
    INNER JOIN users u ON u.account_id = a.id
    WHERE la.account_id = :account_id
      AND (la.follow_id IS NOT NULL OR l.account_id = :account_id)
      AND u.current_sign_in_at >= :active_since
      /*after*/
    ORDER BY l.id ASC
    LIMIT :limit
  SQL
  LocalDistributionIds.optional(:after, 'AND l.id > :after_id')

  InactiveFeedIds = column(<<~SQL.squish)
    SELECT l.id FROM lists l
    WHERE l.account_id IN (
      SELECT u.account_id FROM users u
      WHERE u.confirmed_at IS NOT NULL AND u.current_sign_in_at < :cutoff
    )
    ORDER BY l.id
  SQL

  KnownFeedIds = column(<<~SQL.squish)
    SELECT l.id FROM lists l
    WHERE l.id = ANY(:ids::bigint[])
      AND l.account_id IN (
        SELECT u.account_id FROM users u
        WHERE u.confirmed_at IS NOT NULL AND u.current_sign_in_at >= :cutoff
      )
  SQL

  def self.db(&block)
    translate_errors do
      Qsql.source.with(connection_owner: ApplicationRecord, &block)
    end
  end

  PG_ERRORS = {
    PG::UniqueViolation => Mastodon::Persistence::RecordNotUnique,
    PG::NotNullViolation => Mastodon::Persistence::NotNullViolation,
    PG::ForeignKeyViolation => Mastodon::Persistence::InvalidForeignKey,
    PG::CheckViolation => Mastodon::Persistence::CheckViolation,
    PG::ExclusionViolation => Mastodon::Persistence::ExclusionViolation,
    PG::NumericValueOutOfRange => Mastodon::Persistence::RangeError,
    PG::StringDataRightTruncation => Mastodon::Persistence::ValueTooLong,
    PG::TRSerializationFailure => Mastodon::Persistence::SerializationFailure,
    PG::TRDeadlockDetected => Mastodon::Persistence::Deadlocked,
  }.freeze

  # Rails wraps these PostgreSQL failures in ActiveRecord errors; qsql passes
  # them through, so the translated class keeps controller/error behaviour.
  def self.translate_errors
    yield
  rescue PG::Error => e
    target = PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
    raise unless target

    raise target, "#{e.class}: #{e.message}"
  end
end
