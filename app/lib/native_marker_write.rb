# frozen_string_literal: true

module NativeMarkerWrite
  module_function

  def call(user, attributes)
    # Stock interleaves each lookup with its update, so don't prefetch multiple timelines.
    return unless attributes.keys.one?

    timeline, changes = attributes.each_pair.first
    Marker.transaction do
      row = Qsql.with { |db| NativeMarkerWriteQueries::OwnedMarker.call(db, user_id: user.id, timeline:) }
      # Missing rows use the original find_or_create_by path and its uniqueness handling.
      next unless row

      marker = Marker.instantiate(row.to_h.stringify_keys)
      marker.user = user
      # Retain dirty tracking, optimistic locking, validation, and timestamps.
      marker.update!(changes)
      { timeline => marker }
    end
  end
end
