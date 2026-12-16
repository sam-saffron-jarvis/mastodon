# frozen_string_literal: true

module NotificationDelivery::Queued
  REPLACEMENT_TYPES = %w(update quoted_update collection_update).freeze

  def self.call(receiver_id, activity_id, activity_type, type, options)
    receiver = Account.find(receiver_id)
    activity = find_activity(activity_type, activity_id)
    return true unless activity

    return unless deliver_again?(receiver.id, activity, activity_type, type)

    NotifyService.new.call(receiver, type || activity_type.underscore, activity, **options.symbolize_keys)
  rescue Mastodon::Persistence::RecordNotFound
    true
  end

  def self.deliver_again?(account_id, activity, activity_type, type)
    scope = { account_id:, activity_type:, activity_id: activity.id, type: type&.to_s }
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      if REPLACEMENT_TYPES.include?(type)
        # An update replaces the old one even if the recipient now blocks
        # delivery. This is not an inbox dismissal and does not touch requests.
        NotificationDelivery::Queries::DeleteSimilar.variant(:typed).call(db, **scope)
        true
      else
        !NotificationDelivery::Queries::SimilarExists.call(db, **scope)
      end
    end
  end
  private_class_method :deliver_again?

  def self.find_activity(activity_type, id)
    case activity_type
    when FavouriteEntry::ACTIVITY_TYPE then FavouriteRepository.fetch_entry(id)
    when FollowRequests::ACTIVITY_TYPE then FollowRequests.find(id)
    else activity_type.constantize.find(id)
    end
  end
  private_class_method :find_activity
end
