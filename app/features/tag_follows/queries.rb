# frozen_string_literal: true

# rubocop:disable Rails/SquishedSQLHeredocs -- qsql compiles these statements
# without Active Support, so .squish is unavailable at load time.

# SQL for tag_follows.
#
# TagFollow is a value record (app/models/tag_follow.rb); TagFollows owns these
# statements. Shapes follow the stock ActiveRecord SQL so the same indexes and
# plans are used: the unique (account_id, tag_id) index for follows/unfollows,
# the tag_id index for the fan-out, and the primary key for pages.
module TagFollows
  module Queries
    extend Qsql::Queries

    # Followed-tags index, stock `Paginable#to_a_paginated_by_id` descending
    # branch: ORDER BY id DESC, optional id < max_id and id > since_id.
    Page = many(<<~SQL)
      SELECT f.id, f.account_id, f.tag_id, f.created_at, f.updated_at, to_jsonb(t) AS tag_attributes
      FROM tag_follows f
      JOIN tags t ON t.id = f.tag_id
      WHERE f.account_id = :account_id /*before*/ /*since*/
      ORDER BY f.id DESC
      LIMIT :limit
    SQL
    Page.optional(:before, 'AND f.id < :max_id')
    Page.optional(:since, 'AND f.id > :since_id')

    # The min_id branch: ascending, id > min_id, optional id < max_id. The
    # repository reverses the rows, as `paginate_by_min_id(...).reverse` did.
    PageForward = many(<<~SQL)
      SELECT f.id, f.account_id, f.tag_id, f.created_at, f.updated_at, to_jsonb(t) AS tag_attributes
      FROM tag_follows f
      JOIN tags t ON t.id = f.tag_id
      WHERE f.account_id = :account_id /*after*/ /*before*/
      ORDER BY f.id ASC
      LIMIT :limit
    SQL
    PageForward.optional(:after, 'AND f.id > :min_id')
    PageForward.optional(:before, 'AND f.id < :max_id')

    # `find_or_create_by!`'s find half, and the post-conflict re-read.
    ByAccountAndTag = one(<<~SQL)
      SELECT f.id, f.account_id, f.tag_id, f.created_at, f.updated_at
      FROM tag_follows f
      WHERE f.account_id = :account_id AND f.tag_id = :tag_id
      LIMIT 1 /*lock*/
    SQL
    ByAccountAndTag.optional(:lock, 'FOR UPDATE')

    Insert = one(<<~SQL)
      INSERT INTO tag_follows (account_id, tag_id, created_at, updated_at)
      VALUES (:account_id, :tag_id, :now, :now)
      RETURNING id, account_id, tag_id, created_at, updated_at
    SQL

    Exists = value(<<~SQL)
      SELECT EXISTS (
        SELECT 1 FROM tag_follows f WHERE f.account_id = :account_id AND f.tag_id = :tag_id
      )
    SQL

    TagIdsForAccount = column(<<~SQL)
      SELECT f.tag_id FROM tag_follows f WHERE f.account_id = :account_id
    SQL

    TagIdsForTags = column(<<~SQL)
      SELECT f.tag_id FROM tag_follows f
      WHERE f.account_id = :account_id AND f.tag_id = ANY(:tag_ids::bigint[])
    SQL

    IdForAccountAndTag = value(<<~SQL)
      SELECT id FROM tag_follows WHERE account_id = :account_id AND tag_id = :tag_id LIMIT 1
    SQL

    DeleteById = exec(<<~SQL)
      DELETE FROM tag_follows WHERE id = :id
    SQL

    # `for_local_distribution...find_in_batches`: tag_follows JOIN accounts JOIN
    # users, users signed in within User::ACTIVE_DURATION, ordered by primary key
    # and resumed with id > :after_id. One statement per batch.
    Distribution = many(<<~SQL)
      SELECT f.id, f.account_id
      FROM tag_follows f
      JOIN accounts a ON a.id = f.account_id
      JOIN users u ON u.account_id = a.id
      WHERE u.current_sign_in_at >= :active_since
        AND f.tag_id = ANY(:tag_ids::bigint[])
        /*after*/
      ORDER BY f.id
      LIMIT :limit
    SQL

    Distribution.optional(:after, 'AND f.id > :after_id')

    AccountBatchIds = column(<<~SQL)
      SELECT id FROM tag_follows
      WHERE account_id = :account_id /*after*/
      ORDER BY id
      LIMIT :limit
    SQL
    AccountBatchIds.optional(:after, 'AND id > :after_id')

    ReassignById = exec(<<~SQL)
      UPDATE tag_follows SET account_id = :account_id, updated_at = :now WHERE id = :id AND account_id = :from_id
    SQL

    DeleteAccountBatch = exec(<<~SQL)
      DELETE FROM tag_follows WHERE account_id = :account_id AND id = ANY(:ids::bigint[])
    SQL

    IdsForAccount = column(<<~SQL)
      SELECT id FROM tag_follows WHERE account_id = :account_id
    SQL

    IdsForTag = column(<<~SQL)
      SELECT id FROM tag_follows WHERE tag_id = :tag_id
    SQL
  end
  # rubocop:enable Rails/SquishedSQLHeredocs
end
