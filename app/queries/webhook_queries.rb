# frozen_string_literal: true

# Every remaining statement against webhooks. The Webhook ActiveRecord model
# is retired; this module is the only application-level SQL surface for the
# table.
module WebhookQueries
  extend Qsql::Queries

  fragment :columns, 'id, enabled, events, secret, template, url, created_at, updated_at'

  Find = one 'SELECT {columns} FROM webhooks WHERE id = :id LIMIT 1'

  Count = value 'SELECT COUNT(*) FROM webhooks'

  Page = many <<~SQL
    SELECT {columns} FROM webhooks
    ORDER BY id ASC
    LIMIT :limit OFFSET :offset
  SQL

  # WebhookService: enabled webhooks subscribed to an event, in the stock
  # `pluck(:id)` shape (unordered).
  EnabledIdsForEvent = column <<~SQL
    SELECT id FROM webhooks WHERE enabled = true AND :event = ANY(events)
  SQL

  Insert = one <<~SQL
    INSERT INTO webhooks (enabled, events, secret, template, url, created_at, updated_at)
    VALUES (:enabled, :events, :secret, :template, :url, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE webhooks
    SET enabled = :enabled, events = :events, secret = :secret, template = :template,
        url = :url, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM webhooks WHERE id = :id'
end
