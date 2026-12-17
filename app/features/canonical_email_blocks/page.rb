# frozen_string_literal: true

# min_id requests the next newer page, not the newest page. In either
# direction the API returns the bounded result in descending ID order.
module CanonicalEmailBlocks::Page
  def self.fetch(limit:, min_id: nil, max_id: nil, since_id: nil)
    upward = min_id.present?
    parts = [upward ? :newer : :older]
    binds = { limit: }
    if max_id.present?
      parts << :before
      binds[:before_id] = max_id.to_i
    end
    if upward || since_id.present?
      parts << :after
      binds[:after_id] = (upward ? min_id : since_id).to_i
    end

    rows = CanonicalEmailBlock.read { |db| CanonicalEmailBlocks::Queries::Page.variant(*parts).call(db, **binds) }
    rows.reverse! if upward
    rows.map { |row| CanonicalEmailBlock.from_row(row) }
  end
end
