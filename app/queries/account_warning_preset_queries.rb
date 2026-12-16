# frozen_string_literal: true

# Every statement against account_warning_presets. The AccountWarningPreset
# ActiveRecord model is retired; this module is the only remaining SQL surface
# for the table.
module AccountWarningPresetQueries
  extend Qsql::Queries

  # The retired model's `find` shape: primary key equality with LIMIT 1.
  Find = one <<~SQL.squish
    SELECT id, created_at, text, title, updated_at, action_category
    FROM account_warning_presets
    WHERE id = :id
    LIMIT 1
  SQL

  # A submitted preset contributes only its text to a moderation warning.
  Text = value 'SELECT text FROM account_warning_presets WHERE id = :id'

  # `find` with several ids. The caller preserves the input order when stock
  # did, so the statement itself has no ORDER BY.
  FindMany = many <<~SQL.squish
    SELECT id, created_at, text, title, updated_at, action_category
    FROM account_warning_presets
    WHERE id = ANY(:ids::bigint[])
  SQL

  # The moderation dropdown only needs its label, ID, and action category.
  # Keep the existing unordered traversal.
  All = many <<~SQL.squish
    SELECT id, text, title, action_category
    FROM account_warning_presets
  SQL

  # The retired `alphabetic` scope, including its lack of a tie breaker for
  # rows that share both sort columns.
  Alphabetic = many <<~SQL.squish
    SELECT id, created_at, text, title, updated_at, action_category
    FROM account_warning_presets
    ORDER BY title ASC, text ASC
  SQL

  Count = value <<~SQL.squish
    SELECT count(*)
    FROM account_warning_presets
  SQL

  # Stock INSERT omitted the primary key so the column default consumed one
  # sequence value, and wrote the same current timestamp into both timestamp
  # columns unless a caller had assigned one explicitly.
  Insert = one <<~SQL.squish
    INSERT INTO account_warning_presets (title, text, action_category, created_at, updated_at)
    VALUES (:title, :text, :action_category, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL

  # A caller that assigned the primary key made Active Record include it in
  # the INSERT, leaving the sequence untouched.
  InsertWithId = one <<~SQL.squish
    INSERT INTO account_warning_presets (id, title, text, action_category, created_at, updated_at)
    VALUES (:id, :title, :text, :action_category, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL

  # Stock only issued an UPDATE when an attribute changed, and then wrote the
  # changed columns plus a fresh updated_at.
  Update = one <<~SQL.squish
    UPDATE account_warning_presets
    SET updated_at = :updated_at /*id*/ /*title*/ /*text*/ /*action_category*/ /*created_at*/
    WHERE id = :id_in_database
    RETURNING id, updated_at
  SQL
  Update.optional(:id, ', id = :id')
  Update.optional(:title, ', title = :title')
  Update.optional(:text, ', text = :text')
  Update.optional(:action_category, ', action_category = :action_category')
  Update.optional(:created_at, ', created_at = :created_at')

  # Stock destroy deleted by primary key. A missing row is not an error.
  Delete = exec <<~SQL.squish
    DELETE FROM account_warning_presets
    WHERE id = :id
  SQL
end
