# frozen_string_literal: true

class LocalNotificationWorker
  include Sidekiq::Worker

  def perform(receiver_account_id, activity_id, activity_class_name, type = nil, options = {})
    receiver = Account.find(receiver_account_id)
    if activity_class_name == FavouriteEntry::ACTIVITY_TYPE
      activity = FavouriteRepository.fetch_entry(activity_id)
      return true unless activity

      notification_activity_id = activity.id
    elsif activity_class_name == FollowRequests::ACTIVITY_TYPE
      activity = FollowRequests.find(activity_id)
      return true unless activity

      notification_activity_id = activity_id
    else
      activity = activity_class_name.constantize.find(activity_id)
      notification_activity_id = activity.id
    end

    binds = {
      account_id: receiver.id,
      activity_type: activity_class_name,
      activity_id: notification_activity_id,
      type: type&.to_s,
    }

    # For most notification types, only one notification should exist, and the older one is
    # preferred. For updates, such as when a status is edited, the new notification
    # should replace the previous ones.
    if %w(update quoted_update collection_update).include?(type)
      delete_similar(binds)
    elsif similar_exists?(binds)
      return
    end

    NotifyService.new.call(receiver, type || activity_class_name.underscore, activity, **options.symbolize_keys)
  rescue Mastodon::Persistence::RecordNotFound
    true
  end

  private

  def query_variant(binds)
    binds[:type] ? :typed : :untyped
  end

  def similar_exists?(binds)
    variant = query_variant(binds)
    args = variant == :typed ? binds : binds.except(:type)
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      !NotificationMaintenanceQueries::SimilarExists.variant(variant).call(db, **args).nil?
    end
  end

  def delete_similar(binds)
    variant = query_variant(binds)
    args = variant == :typed ? binds : binds.except(:type)
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NotificationMaintenanceQueries::DeleteSimilar.variant(variant).call(db, **args)
    end
  end
end
