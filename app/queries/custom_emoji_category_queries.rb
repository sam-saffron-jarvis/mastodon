# frozen_string_literal: true

# Every statement against custom_emoji_categories. The CustomEmojiCategory
# ActiveRecord model is retired; this module is the only remaining SQL surface
# for the table.
module CustomEmojiCategoryQueries
  extend Qsql::Queries

  # Column order follows the retired table so #attributes keeps the same shape.
  fragment :columns, 'id, name, created_at, updated_at, featured_emoji_id'

  Find = one <<~SQL.squish
    SELECT {columns} FROM custom_emoji_categories WHERE id = :id LIMIT 1
  SQL

  FindByName = one <<~SQL.squish
    SELECT {columns} FROM custom_emoji_categories WHERE name = :name LIMIT 1
  SQL

  # PostgreSQL's create_or_find_by_lock is FOR UPDATE when the caller has
  # an open transaction. Only the recovery path uses these statements.
  LockByName = one <<~SQL.squish
    SELECT {columns} FROM custom_emoji_categories WHERE name = :name LIMIT 1 FOR UPDATE
  SQL

  # The API's stock `includes(:category)` loaded one row per distinct foreign
  # key. The replacement preload keeps the same set in one statement.
  FindMany = many <<~SQL.squish
    SELECT {columns} FROM custom_emoji_categories WHERE id = ANY(:ids::bigint[])
  SQL

  Alphabetic = many <<~SQL.squish
    SELECT {columns} FROM custom_emoji_categories ORDER BY name ASC
  SQL

  Count = value <<~SQL.squish
    SELECT count(*) FROM custom_emoji_categories
  SQL

  # `validates :name, uniqueness: true` used a LIMIT 1 existence read. The
  # persisted form excludes the row itself, as Active Record's validator did.
  Uniqueness = value <<~SQL.squish
    SELECT 1 AS one FROM custom_emoji_categories WHERE name = :name LIMIT 1
  SQL

  UniquenessExcept = value <<~SQL.squish
    SELECT 1 AS one FROM custom_emoji_categories WHERE name = :name AND id != :id LIMIT 1
  SQL

  # Stock INSERT omitted the primary key so the column default consumed one
  # sequence value, and wrote the same current timestamp into both timestamp
  # columns unless a caller had assigned one explicitly.
  Insert = one <<~SQL.squish
    INSERT INTO custom_emoji_categories (created_at, featured_emoji_id, name, updated_at)
    VALUES (:created_at, :featured_emoji_id, :name, :updated_at)
    RETURNING id, created_at, updated_at
  SQL

  # A caller that assigned the primary key made Active Record include it in
  # the INSERT, leaving the sequence untouched.
  InsertWithId = one <<~SQL.squish
    INSERT INTO custom_emoji_categories (id, created_at, featured_emoji_id, name, updated_at)
    VALUES (:id, :created_at, :featured_emoji_id, :name, :updated_at)
    RETURNING id, created_at, updated_at
  SQL

  # Stock only issued an UPDATE when an attribute changed, and then wrote the
  # changed columns plus a fresh updated_at.
  Update = one <<~SQL.squish
    UPDATE custom_emoji_categories
    SET updated_at = :updated_at /*name*/ /*featured_emoji_id*/ /*created_at*/
    WHERE id = :id
    RETURNING id, updated_at
  SQL
  Update.optional(:name, ', name = :name')
  Update.optional(:featured_emoji_id, ', featured_emoji_id = :featured_emoji_id')
  Update.optional(:created_at, ', created_at = :created_at')

  # Stock destroy deleted by primary key. A missing row is not an error.
  Delete = exec <<~SQL.squish
    DELETE FROM custom_emoji_categories WHERE id = :id
  SQL
end
