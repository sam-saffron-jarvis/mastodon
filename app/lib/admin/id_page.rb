# frozen_string_literal: true

module Admin::IdPage
  module_function

  def load(model, query, limit, max_id: nil, since_id: nil, min_id: nil)
    forward = min_id.present?
    parts = [forward ? :ascending : :descending]
    binds = { limit: limit }
    if max_id.present?
      cursor = max_id.to_i
      return [] if cursor <= 0

      if model.cast_id(cursor)
        parts << :before
        binds[:max_id] = cursor
      end
    end
    after = forward ? min_id : since_id
    if after.present? && after.to_i.positive?
      cursor = model.cast_id(after.to_i)
      return [] if cursor.nil?

      parts << :after
      binds[:after_id] = cursor
    end

    rows = model.read { |db| query.variant(*parts).call(db, **binds) }
    rows = rows.reverse if forward
    rows.map { |row| model.instantiate(row.to_h) }
  end
end
