# frozen_string_literal: true

# Every instance_moderation_notes statement in the application. The
# InstanceModerationNote ActiveRecord model is retired; this module is the only
# remaining SQL surface for the table.
module InstanceModerationNoteQueries
  extend Qsql::Queries

  # The column list keeps the retired table definition's order so row objects
  # built from it keep the same attribute shape.
  fragment :columns, 'id, account_id, content, domain, created_at, updated_at'

  # The retired model's `find` shape: primary key equality with LIMIT 1.
  Find = one 'SELECT {columns} FROM instance_moderation_notes WHERE id = :id LIMIT 1'

  # `find` with several ids. The caller preserves Active Record's all-or-nothing
  # contract; the statement itself has no ORDER BY, like `where(id: ids)`.
  FindMany = many 'SELECT {columns} FROM instance_moderation_notes WHERE id = ANY(:ids::bigint[])'

  # `Instance#moderation_notes` without `.chronological`: the association had no
  # ORDER BY. Only the ordered form is called today; keep both so the stock
  # distinction stays available.
  ForDomain = many 'SELECT {columns} FROM instance_moderation_notes WHERE domain = :domain'

  # The retired `chronological` scope: `reorder(id: :asc)`, and nothing else.
  ForDomainChronological = many 'SELECT {columns} FROM instance_moderation_notes WHERE domain = :domain ORDER BY id ASC'

  Count = value 'SELECT COUNT(*) FROM instance_moderation_notes'

  # The retired model's INSERT: no primary key (the column default consumes one
  # sequence value), the same timestamp for both timestamp columns unless the
  # caller assigned one, and no ON CONFLICT, so a constraint violation still
  # reaches the caller as the translated ActiveRecord error.
  Insert = value <<~SQL.squish
    INSERT INTO instance_moderation_notes (account_id, content, created_at, domain, updated_at)
    VALUES (:account_id, :content, :created_at, :domain, :updated_at)
    RETURNING id
  SQL

  # Stock destroyed by primary key; a missing row is not an error.
  Delete = exec 'DELETE FROM instance_moderation_notes WHERE id = :id'

  # Account dependent destroy: the association's unsorted snapshot. Stock
  # loaded the full rows; only the ids are needed to issue the same per-row
  # DELETE, in the same association order.
  IdsForAccount = column 'SELECT id FROM instance_moderation_notes WHERE account_id = :account_id'
end
