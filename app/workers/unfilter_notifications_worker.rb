# frozen_string_literal: true

class UnfilterNotificationsWorker
  include Sidekiq::Worker
  include Redisable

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
    status_ids = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NotificationMaintenanceQueries::DirectMentionStatusIds.call(db, account_id: @recipient.id, from_account_id: @from_account.id)
    end
    return if status_ids.empty?

    Status.where(id: status_ids).find_each do |status|
      AccountConversation.add_status(@recipient, status)
    end
  end

  def unfilter_notifications!
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NotificationMaintenanceQueries::UnfilterForSender.call(db, account_id: @recipient.id, from_account_id: @from_account.id)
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
