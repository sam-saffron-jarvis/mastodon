# frozen_string_literal: true

module Bookmarks::Page
  Entry = Data.define(:id, :status)

  # Select by bookmark id, but return the joined status directly to the
  # timeline renderer. A malformed, present cursor binds NULL; it is not
  # equivalent to leaving that bound off the statement.
  def self.load(account_id, limit, cursors)
    ascending = cursors[:min_id].present?
    upper = cursors[:max_id]
    lower = ascending ? cursors[:min_id] : cursors[:since_id]
    query = ascending ? Bookmarks::Queries::PageUp : Bookmarks::Queries::PageDown
    binds = { account_id:, limit: }
    parts = []
    if upper.present?
      parts << :before
      binds[:max_id] = StatusGraph::Record::ID_TYPE.serialize(upper)
    end
    if lower.present?
      parts << :after
      binds[:lower_id] = StatusGraph::Record::ID_TYPE.serialize(lower)
    end

    rows = Qsql.source.with(connection_owner: ApplicationRecord) { |db| query.variant(*parts).call(db, **binds) }
    rows.reverse! if ascending
    rows.map { |row| Entry.new(row.bookmark_id, row) }
  end
end
