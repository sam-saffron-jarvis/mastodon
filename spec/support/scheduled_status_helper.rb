# frozen_string_literal: true

# Seeds and reads scheduled_statuses rows without an ActiveRecord model. Tests
# use the same connection as the code under test so transactional fixtures,
# DatabaseCleaner and explicit transactions keep working.
module ScheduledStatusHelper
  def create_scheduled_status(account:, scheduled_at: 20.hours.from_now, params: {}, media: [])
    connection = ApplicationRecord.connection
    id = connection.select_value(<<~SQL.squish)
      INSERT INTO scheduled_statuses (account_id, params, scheduled_at)
      VALUES (#{connection.quote(account.id)}, #{connection.quote(params.to_json)}::jsonb, #{connection.quote(scheduled_at)})
      RETURNING id
    SQL
    Array(media).each { |attachment| attachment.update!(scheduled_status_id: id) }
    scheduled_status_row(id)
  end

  def scheduled_status_row(id)
    connection = ApplicationRecord.connection
    row = connection.select_one(<<~SQL.squish)
      SELECT id, account_id, params, scheduled_at
      FROM scheduled_statuses
      WHERE id = #{connection.quote(id)}
    SQL
    return unless row

    NativeScheduledStatus::Status.new(
      id: row['id'].to_i,
      account_id: row['account_id'].to_i,
      params: JSON.parse(row['params'] || '{}'),
      scheduled_at: scheduled_at_time(row['scheduled_at'])
    )
  end

  def scheduled_status_count(account)
    connection = ApplicationRecord.connection
    connection.select_value(<<~SQL.squish).to_i
      SELECT COUNT(*) FROM scheduled_statuses WHERE account_id = #{connection.quote(account.id)}
    SQL
  end

  def scheduled_status_media_ids(id)
    connection = ApplicationRecord.connection
    connection.select_values(<<~SQL.squish).map(&:to_i)
      SELECT id FROM media_attachments
      WHERE scheduled_status_id = #{connection.quote(id)}
      ORDER BY id
    SQL
  end

  # raw select_one returns timestamps without a zone; keep both shapes comparable.
  def scheduled_at_time(value)
    value.is_a?(String) ? Time.zone.parse(value) : value&.in_time_zone
  end
end

RSpec.configure do |config|
  config.include ScheduledStatusHelper
end
