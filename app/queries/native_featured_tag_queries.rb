# frozen_string_literal: true

# rubocop:disable Rails/SquishedSQLHeredocs -- qsql compiles these statements
# without Active Support, so .squish is unavailable at load time.

# SQL for featured_tags.
#
# FeaturedTag is a value record (app/models/featured_tag.rb); FeaturedTags owns
# these statements. Statements keep the stock ActiveRecord SQL shape so the
# same indexes and plans are used. In particular the #increment and #decrement
# statements below keep the meaning of the stock model's `pick(:created_at)`
# under Status's default scope (`ORDER BY statuses.id DESC LIMIT 1`).
module NativeFeaturedTagQueries
  extend Qsql::Queries

  # Account lookup for the public featured-tags action (not account show).
  ApiAccount = one <<~SQL
    SELECT id, username, domain, suspended_at, requested_deletion_at
    FROM accounts WHERE id = :account_id AND requested_deletion_at IS NULL
  SQL

  # Rows for one account, optionally narrowed to tag ids. Tag attributes come
  # along in the same statement, like the stock `includes(:tag)` association.
  ForAccount = many(<<~SQL)
    SELECT to_jsonb(f) AS attributes, to_jsonb(t) AS tag_attributes
    FROM featured_tags f
    LEFT JOIN tags t ON t.id = f.tag_id
    WHERE f.account_id = :account_id /*tag_ids*/
    /*order*/
  SQL
  ForAccount.optional(:tag_ids, 'AND f.tag_id = ANY(:tag_ids::bigint[])')
  ForAccount.optional(:order_id, order: 'ORDER BY f.id ASC')
  ForAccount.optional(:order_statuses_count, order: 'ORDER BY f.statuses_count DESC')

  # ActivityPub::FetchFeaturedTagsCollectionService: same account, tag names in a set.
  ForAccountAndTagNames = many(<<~SQL)
    SELECT to_jsonb(f) AS attributes, to_jsonb(t) AS tag_attributes
    FROM featured_tags f
    JOIN tags t ON t.id = f.tag_id
    WHERE f.account_id = :account_id AND t.name = ANY(:tag_names::text[]) /*order*/
  SQL
  ForAccountAndTagNames.optional(:order_id, order: 'ORDER BY f.id ASC')

  ById = one(<<~SQL)
    SELECT to_jsonb(f) AS attributes, to_jsonb(t) AS tag_attributes
    FROM featured_tags f
    LEFT JOIN tags t ON t.id = f.tag_id
    WHERE f.id = :id /*owned*/
  SQL
  ById.optional(:owned, 'AND f.account_id = :account_id')

  ByAccountAndName = one(<<~SQL)
    SELECT to_jsonb(f) AS attributes, to_jsonb(t) AS tag_attributes
    FROM featured_tags f
    LEFT JOIN tags t ON t.id = f.tag_id
    WHERE f.account_id = :account_id AND f.name = :name
  SQL

  TagIdsForAccount = column(<<~SQL)
    SELECT f.tag_id FROM featured_tags f WHERE f.account_id = :account_id
  SQL

  TagIdsForTags = column(<<~SQL)
    SELECT f.tag_id FROM featured_tags f
    WHERE f.account_id = :account_id AND f.tag_id = ANY(:tag_ids::bigint[])
  SQL

  NamesForAccount = column(<<~SQL)
    SELECT f.name FROM featured_tags f WHERE f.account_id = :account_id
  SQL

  CountForAccount = value(<<~SQL)
    SELECT count(*) FROM featured_tags f WHERE f.account_id = :account_id
  SQL

  Exists = value(<<~SQL)
    SELECT EXISTS (
      SELECT 1 FROM featured_tags f WHERE f.account_id = :account_id AND f.tag_id = :tag_id
    )
  SQL

  Insert = one(<<~SQL)
    INSERT INTO featured_tags (account_id, tag_id, name, statuses_count, last_status_at, created_at, updated_at)
    VALUES (:account_id, :tag_id, :name, :statuses_count, :last_status_at, :now, :now)
    RETURNING to_jsonb(featured_tags) AS attributes
  SQL

  InsertAll = exec(<<~SQL)
    INSERT INTO featured_tags (account_id, tag_id, statuses_count, created_at, updated_at)
    SELECT pairs.account_id, pairs.tag_id, 0, :now, :now
    FROM unnest(:account_ids::bigint[], :tag_ids::bigint[]) AS pairs(account_id, tag_id)
    ON CONFLICT (account_id, tag_id) DO NOTHING
  SQL

  UpdateName = one(<<~SQL)
    UPDATE featured_tags SET name = :name, updated_at = :now
    WHERE id = :id
    RETURNING to_jsonb(featured_tags) AS attributes
  SQL

  Destroy = exec(<<~SQL)
    DELETE FROM featured_tags WHERE id = :id
  SQL

  IncrementTargets = many <<~SQL
    SELECT id, statuses_count FROM featured_tags
    WHERE account_id = :account_id AND tag_id = ANY(:tag_ids::bigint[])
    ORDER BY id ASC
  SQL

  IncrementFor = exec <<~SQL
    UPDATE featured_tags
    SET statuses_count = :statuses_count, last_status_at = :last_status_at, updated_at = :now
    WHERE id = :id AND account_id = :account_id
  SQL

  DecrementCount = one(<<~SQL)
    UPDATE featured_tags SET statuses_count = :statuses_count, updated_at = :now
    WHERE id = :id AND account_id = :account_id
    RETURNING to_jsonb(featured_tags) AS attributes
  SQL

  DecrementCountAndClearLastStatus = one(<<~SQL)
    UPDATE featured_tags SET statuses_count = 0, last_status_at = NULL, updated_at = :now
    WHERE id = :id AND account_id = :account_id
    RETURNING to_jsonb(featured_tags) AS attributes
  SQL

  DecrementCountAndSetLastStatus = one(<<~SQL)
    UPDATE featured_tags
    SET statuses_count = :statuses_count, last_status_at = :last_status_at, updated_at = :now
    WHERE id = :id AND account_id = :account_id
    RETURNING to_jsonb(featured_tags) AS attributes
  SQL

  # featured_tag.visible_tagged_account_statuses.count
  VisibleStatusCount = value(<<~SQL)
    SELECT count(*)
    FROM statuses s
    JOIN statuses_tags st ON st.status_id = s.id
    WHERE s.account_id = :account_id
      AND s.deleted_at IS NULL
      AND s.visibility IN (0, 1)
      AND st.tag_id = :tag_id
  SQL

  # featured_tag.visible_tagged_account_statuses.pick(:created_at): the default
  # status scope orders by id DESC, so this is the newest visible tagged status.
  VisibleLatestCreatedAt = value(<<~SQL)
    SELECT s.created_at
    FROM statuses s
    JOIN statuses_tags st ON st.status_id = s.id
    WHERE s.account_id = :account_id
      AND s.deleted_at IS NULL
      AND s.visibility IN (0, 1)
      AND st.tag_id = :tag_id
    ORDER BY s.id DESC
    LIMIT 1
  SQL

  VisibleLatestCreatedAtBefore = value(<<~SQL)
    SELECT s.created_at
    FROM statuses s
    JOIN statuses_tags st ON st.status_id = s.id
    WHERE s.account_id = :account_id
      AND s.deleted_at IS NULL
      AND s.visibility IN (0, 1)
      AND st.tag_id = :tag_id
      AND s.id < :before_status_id
    ORDER BY s.id DESC
    LIMIT 1
  SQL

  # includes(:tag).where(account:, tags: {name:}).delete_all
  DestroyForAccountAndTagNames = exec(<<~SQL)
    DELETE FROM featured_tags f
    WHERE f.account_id = :account_id
      AND f.tag_id IN (SELECT t.id FROM tags t WHERE t.name = ANY(:tag_names::text[]))
  SQL

  # where.not(tag: {name:}).delete_all on an inner join to tags. Stock's empty
  # array lowered to `NOT (name IN (NULL))`, which deletes nothing; the caller
  # keeps that behaviour and only calls this statement with names present.
  DestroyForAccountExcludingTagNames = exec(<<~SQL)
    DELETE FROM featured_tags f
    WHERE f.account_id = :account_id
      AND f.tag_id IN (SELECT t.id FROM tags t WHERE t.name <> ALL(:tag_names::text[]))
  SQL

  # Rails uses selected IDs for scoped in_batches, not a table-wide range.
  PurgeBatchIds = column <<~SQL
    SELECT id FROM featured_tags WHERE account_id = :account_id /*after*/ ORDER BY id ASC LIMIT 1000
  SQL
  PurgeBatchIds.optional(:after, 'AND id > :after_id')

  DestroyForAccount = exec <<~SQL
    DELETE FROM featured_tags WHERE account_id = :account_id AND id = ANY(:ids)
  SQL
end
# rubocop:enable Rails/SquishedSQLHeredocs
