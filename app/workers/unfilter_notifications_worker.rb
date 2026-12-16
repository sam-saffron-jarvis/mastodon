# frozen_string_literal: true

class UnfilterNotificationsWorker
  include Sidekiq::Worker
  include Redisable

  BATCH_SIZE = 1_000

  def perform(account_id, from_account_id)
    account_id = Account.cast_id(account_id)
    from_account_id = Account.cast_id(from_account_id)
    return unless account_id && from_account_id

    pair = { account_id:, from_account_id: }
    return unless Notifications.read { |db| NotificationDelivery::Queries::MergeAccountsExist.call(db, **pair) }

    merge_conversations(**pair)
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NotificationDelivery::Queries::UnfilterForSender.call(db, **pair)
    end

    remaining = redis.decr("notification_unfilter_jobs:#{account_id}")
    NotificationDelivery::Stream.publish(account_id, :notifications_merged) { '1' } if remaining <= 0
  end

  private

  def merge_conversations(account_id:, from_account_id:)
    before_id = nil
    loop do
      rows = direct_mention_batch(account_id:, from_account_id:, before_id:)
      break if rows.empty?

      statuses = Status.find_many(rows.map(&:status_id).uniq).index_by(&:id)
      rows.each do |row|
        status = statuses[row.status_id]
        AccountConversation.add_status(account_id, status) if status
      end
      break if rows.size < BATCH_SIZE

      before_id = rows.last.id
    end
  end

  def direct_mention_batch(account_id:, from_account_id:, before_id:)
    query = NotificationDelivery::Queries::DirectMentionBatch
    binds = { account_id:, from_account_id:, limit: BATCH_SIZE }
    if before_id
      query = query.variant(:before)
      binds[:before_id] = before_id
    end
    Notifications.read { |db| query.call(db, **binds) }
  end
end
