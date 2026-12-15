# frozen_string_literal: true

# Every remaining statement against fasp_subscriptions. The
# Fasp::Subscription ActiveRecord model is retired; this module is the only
# application-level SQL surface for the table.
module FaspSubscriptionQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL
    id, fasp_provider_id, category, subscription_type, max_batch_size,
    threshold_likes, threshold_replies, threshold_shares, threshold_timeframe,
    created_at, updated_at
  SQL

  Count = value 'SELECT count(*) FROM fasp_subscriptions'

  Find = one 'SELECT {columns} FROM fasp_subscriptions WHERE id = :id LIMIT 1'

  FindOwned = one <<~SQL
    SELECT {columns} FROM fasp_subscriptions
    WHERE id = :id AND fasp_provider_id = :fasp_provider_id
    LIMIT 1
  SQL

  Rows = many <<~SQL
    SELECT {columns} FROM fasp_subscriptions
    WHERE TRUE /*category*/ /*subscription_type*/ /*active*/
    ORDER BY id ASC
  SQL
  Rows.optional(:category, 'AND category = :category')
    .optional(:subscription_type, 'AND subscription_type = :subscription_type')
    .optional(:active, <<~SQL)
      AND EXISTS (
        SELECT 1 FROM fasp_capabilities c
        WHERE c.fasp_provider_id = fasp_subscriptions.fasp_provider_id
          AND c.name = 'data_sharing'
          AND c.enabled = true
      )
    SQL

  Insert = one <<~SQL
    INSERT INTO fasp_subscriptions
      (fasp_provider_id, category, subscription_type, max_batch_size, threshold_likes,
       threshold_replies, threshold_shares, threshold_timeframe, created_at, updated_at)
    VALUES
      (:fasp_provider_id, :category, :subscription_type, :max_batch_size, :threshold_likes,
       :threshold_replies, :threshold_shares, :threshold_timeframe, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM fasp_subscriptions WHERE id = :id'

  DeleteForProvider = exec 'DELETE FROM fasp_subscriptions WHERE fasp_provider_id = :fasp_provider_id'
end
