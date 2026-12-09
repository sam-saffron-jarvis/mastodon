# frozen_string_literal: true

# Seeds and reads markers rows without an ActiveRecord model. Tests use the same
# connection as the code under test so transactional fixtures, DatabaseCleaner
# and explicit transactions keep working.
module MarkerHelper
  def create_marker(user, timeline: 'home', last_read_id: 0, lock_version: 0, created_at: Time.current, updated_at: created_at)
    connection = ApplicationRecord.connection
    id = connection.select_value(<<~SQL.squish)
      INSERT INTO markers (user_id, timeline, last_read_id, lock_version, created_at, updated_at)
      VALUES (#{connection.quote(user.id)}, #{connection.quote(timeline)}, #{connection.quote(last_read_id)},
              #{connection.quote(lock_version)}, #{connection.quote(created_at)}, #{connection.quote(updated_at)})
      RETURNING id
    SQL
    marker_row(id)
  end

  # markers_id_seq is not transactional: a rolled-back INSERT still burns a
  # value, and a never-used sequence reports last_value 1 with is_called false.
  def markers_sequence
    last_value, is_called = ApplicationRecord.connection.select_rows('SELECT last_value, is_called FROM markers_id_seq').first
    is_called ? last_value.to_i : 0
  end

  # select_one casts timestamps to Time; keep both shapes comparable.
  def marker_time(value)
    value.is_a?(String) ? Time.zone.parse(value) : value.in_time_zone
  end

  def marker_row(id)
    row = ApplicationRecord.connection.select_one(<<~SQL.squish)
      SELECT id, last_read_id, lock_version, updated_at FROM markers WHERE id = #{ApplicationRecord.connection.quote(id)}
    SQL
    return unless row

    NativeMarker::Marker.new(id: row['id'].to_i, last_read_id: row['last_read_id'].to_i,
                             lock_version: row['lock_version'].to_i, updated_at: marker_time(row['updated_at']))
  end

  def marker_rows(user)
    ApplicationRecord.connection.select_all(<<~SQL.squish).map do |row|
      SELECT timeline, last_read_id, lock_version FROM markers WHERE user_id = #{ApplicationRecord.connection.quote(user.id)} ORDER BY timeline
    SQL
      [row['timeline'], row['last_read_id'].to_i, row['lock_version'].to_i]
    end
  end
end

RSpec.configure do |config|
  config.include MarkerHelper
end
