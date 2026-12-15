# frozen_string_literal: true

class UnfilterNotificationsWorker
  include Sidekiq::Worker
  include Redisable

  BATCH_SIZE = 1_000

  def perform(account_id, from_account_id)
    @from_account = Account.find_by(id: from_account_id)
    @recipient    = Account.find_by(id: account_id)

    return if @from_account.nil? || @recipient.nil?

    push_to_conversations!
    unfilter_notifications!
    decrement_worker_count!
  end

  private

  def push_to_conversations!
    before_id = nil
    loop do
      rows = direct_mention_batch(before_id)
      break if rows.empty?

      statuses = Status.find_many(rows.map(&:status_id).uniq).index_by(&:id)
      rows.each do |row|
        status = statuses[row.status_id]
        AccountConversation.add_status(@recipient, status) if status
      end
      break if rows.size < BATCH_SIZE

      before_id = rows.last.id
    end
  end

  def direct_mention_batch(before_id)
    query = NotificationDelivery::Queries::DirectMentionBatch
    binds = { account_id: @recipient.id, from_account_id: @from_account.id, limit: BATCH_SIZE }
    if before_id
      query = query.variant(:before)
      binds[:before_id] = before_id
    end
    Notification.read { |db| query.call(db, **binds) }
  end

  def unfilter_notifications!
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NotificationDelivery::Queries::UnfilterForSender.call(db, account_id: @recipient.id, from_account_id: @from_account.id)
    end
  end

  def decrement_worker_count!
    value = redis.decr("notification_unfilter_jobs:#{@recipient.id}")
    push_streaming_event! if value <= 0 && subscribed_to_streaming_api?
  end

  def push_streaming_event!
    redis.publish("timeline:#{@recipient.id}:notifications", { event: :notifications_merged, payload: '1' }.to_json)
  end

  def subscribed_to_streaming_api?
    redis.exists?("subscribed:timeline:#{@recipient.id}") || redis.exists?("subscribed:timeline:#{@recipient.id}:notifications")
  end
end
