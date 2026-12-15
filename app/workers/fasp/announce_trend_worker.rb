# frozen_string_literal: true

class Fasp::AnnounceTrendWorker < Fasp::BaseWorker
  sidekiq_options retry: 5

  def perform(status_id, trend_source)
    status = ::Status.find(status_id)
    return unless status.public_visibility? && status.account.indexable?

    Fasp::Subscription.active_for(category: 'content', subscription_type: 'trends').each do |subscription|
      with_provider(subscription.fasp_provider) do
        announce(subscription, status.uri) if trending?(subscription, status, trend_source)
      end
    end
  rescue Mastodon::Persistence::RecordNotFound
    # status might not exist anymore, in which case there is nothing to do
  end

  private

  def trending?(subscription, status, trend_source)
    threshold = threshold_for(subscription, trend_source)
    count = case trend_source
            when 'favourite'
              FavouriteRepository.count_for(status.id, since: subscription.timeframe_start)
            when 'reblog'
              Status.read { |db| FaspTrendQueries::ReblogCountSince.call(db, status_id: status.id, since: subscription.timeframe_start) }
            when 'reply'
              Status.read { |db| FaspTrendQueries::ReplyCountSince.call(db, status_id: status.id, since: subscription.timeframe_start) }
            else
              0
            end
    count >= threshold
  end

  def threshold_for(subscription, trend_source)
    case trend_source
    when 'favourite'
      subscription.threshold_likes
    when 'reblog'
      subscription.threshold_shares
    when 'reply'
      subscription.threshold_replies
    end
  end

  def announce(subscription, uri)
    Fasp::Request.new(subscription.fasp_provider).post('/data_sharing/v0/announcements', body: {
      source: {
        subscription: {
          id: subscription.id.to_s,
        },
      },
      category: 'content',
      eventType: 'trending',
      objectUris: [uri],
    })
  end
end
