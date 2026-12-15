# frozen_string_literal: true

class FanOutOnWriteService < BaseService
  include Redisable

  BATCH_SIZE = 1_000

  # Push a status into home and mentions feeds
  # @param [Status] status
  # @param [Hash] options
  # @option options [Boolean] update
  # @option options [Array<Integer>] silenced_account_ids
  # @option options [Boolean] skip_notifications
  def call(status, options = {})
    @status    = status
    @account   = status.account
    @options   = options

    return if @status.proper.account.suspended?

    warm_payload_cache!

    fan_out_to_local_recipients!
    fan_out_to_public_recipients! if broadcastable?
    fan_out_to_public_streams! if broadcastable?
  end

  private

  def fan_out_to_local_recipients!
    deliver_to_self!

    unless @options[:skip_notifications]
      notify_quoted_account!
      notify_mentioned_accounts!
      notify_about_update! if update?
    end

    case @status.visibility.to_sym
    when :public, :unlisted, :private
      deliver_to_all_followers!
      deliver_to_lists!
    when :limited
      deliver_to_mentioned_followers!
    else
      deliver_to_mentioned_followers!
      deliver_to_conversation!
    end
  end

  def fan_out_to_public_recipients!
    deliver_to_hashtag_followers!
  end

  def fan_out_to_public_streams!
    broadcast_to_hashtag_streams!
    broadcast_to_public_streams!
  end

  def deliver_to_self!
    FeedManager.instance.push_to_home(@account, @status, update: update?) if @account.local?
  end

  def notify_quoted_account!
    return unless @status.quote&.quoted_account&.local? && @status.quote&.accepted?

    LocalNotificationWorker.perform_async(@status.quote.quoted_account_id, @status.quote.id, 'Quote', 'quote')
  end

  def notify_mentioned_accounts!
    each_recipient_batch(NotificationDelivery::Queries::LocalMentionBatch, status_id: @status.id) do |batch|
      LocalNotificationWorker.push_bulk(batch) do |mention|
        options = { 'silenced' => true } if @options[:silenced_account_ids]&.include?(mention.account_id)

        [mention.account_id, mention.id, 'Mention', 'mention', options].compact
      end

      next unless update?

      # This may result in duplicate update payloads, but this ensures clients
      # are aware of edits to posts only appearing in mention notifications
      # (e.g. private mentions or mentions by people they do not follow)
      PushUpdateWorker.push_bulk(batch.filter { |mention| subscribed_to_streaming_api?(mention.account_id) }) do |mention|
        [mention.account_id, @status.id, "timeline:#{mention.account_id}:notifications", { 'update' => true }]
      end
    end
  end

  def notify_about_update!
    account_ids = Status.read do |db|
      StatusGraphQueries::LocalRebloggerAccountIdsForStatus.call(db, status_id: @status.id).map(&:account_id)
    end
    account_ids.each_slice(1_000) do |batch|
      LocalNotificationWorker.push_bulk(batch) do |account_id|
        [account_id, @status.id, 'Status', 'update']
      end
    end

    Quotes::Accepted.each_recipient_batch(@status.id) do |quotes|
      LocalNotificationWorker.push_bulk(quotes) do |quote|
        [quote.account_id, quote.status_id, 'Status', 'quoted_update']
      end
    end
  end

  def deliver_to_all_followers!
    each_recipient_batch(NotificationDelivery::Queries::LocalFollowerBatch, author_id: @account.id, active_since: User::Activity::ACTIVE_DURATION.ago) do |followers|
      FeedInsertWorker.push_bulk(followers) do |follower|
        [@status.id, follower.id, 'home', { 'update' => update? }]
      end
    end
  end

  def deliver_to_hashtag_followers!
    TagFollows.each_local_distribution_batch(@status.tags.map(&:id)) do |follows|
      FeedInsertWorker.push_bulk(follows) do |follow|
        [@status.id, follow.account_id, 'tags', { 'update' => update? }]
      end
    end
  end

  def deliver_to_lists!
    Lists::List.each_local_distribution_id_batch(@account.id) do |list_ids|
      FeedInsertWorker.push_bulk(list_ids) do |list_id|
        [@status.id, list_id, 'list', { 'update' => update? }]
      end
    end
  end

  def deliver_to_mentioned_followers!
    each_recipient_batch(NotificationDelivery::Queries::MentionedLocalFollowerBatch, author_id: @account.id, status_id: @status.id,
                                                                               active_since: User::Activity::ACTIVE_DURATION.ago) do |mentions|
      FeedInsertWorker.push_bulk(mentions) do |mention|
        [@status.id, mention.account_id, 'home', { 'update' => update? }]
      end
    end
  end

  def each_recipient_batch(query, **binds)
    after_id = nil
    loop do
      rows = Notification.read do |db|
        if after_id
          query.variant(:after).call(db, **binds, after_id:, limit: BATCH_SIZE)
        else
          query.call(db, **binds, limit: BATCH_SIZE)
        end
      end
      break if rows.empty?

      yield rows
      break if rows.size < BATCH_SIZE

      after_id = rows.last.id
    end
  end

  def broadcast_to_hashtag_streams!
    @status.tags.map(&:name).each do |hashtag|
      redis.publish("timeline:hashtag:#{hashtag.downcase}", anonymous_payload)
      redis.publish("timeline:hashtag:#{hashtag.downcase}:local", anonymous_payload) if @status.local?
    end
  end

  def broadcast_to_public_streams!
    return if @status.reply? && @status.in_reply_to_account_id != @account.id

    redis.publish('timeline:public', anonymous_payload)
    redis.publish(@status.local? ? 'timeline:public:local' : 'timeline:public:remote', anonymous_payload)

    if @status.with_media?
      redis.publish('timeline:public:media', anonymous_payload)
      redis.publish(@status.local? ? 'timeline:public:local:media' : 'timeline:public:remote:media', anonymous_payload)
    end
  end

  def deliver_to_conversation!
    AccountConversation.add_status(@account, @status) unless update?
  end

  def warm_payload_cache!
    Rails.cache.write("fan-out/#{@status.id}", rendered_status)
  end

  def anonymous_payload
    @anonymous_payload ||= JSON.generate({
      event: update? ? :'status.update' : :update,
      payload: rendered_status,
    }.as_json)
  end

  def rendered_status
    @rendered_status ||= InlineRenderer.render(@status, nil, :status)
  end

  def update?
    @options[:update]
  end

  def broadcastable?
    @status.public_visibility? && !@status.reblog? && !@account.silenced?
  end

  def subscribed_to_streaming_api?(account_id)
    redis.exists?("subscribed:timeline:#{account_id}") || redis.exists?("subscribed:timeline:#{account_id}:notifications")
  end
end
