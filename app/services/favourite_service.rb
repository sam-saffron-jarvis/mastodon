# frozen_string_literal: true

class FavouriteService < BaseService
  include Authorization
  include Payloadable

  # Favourite a status and notify remote user
  # @param [Account] account
  # @param [Status] status
  # @return [FavouriteEntry]
  def call(account, status)
    authorize_with account, status, :favourite?

    favourite = FavouriteRepository.find(account_id: account.id, status_id: status.id)

    return favourite unless favourite.nil?

    favourite = FavouriteRepository.create!(account: account, status: status)

    Trends.statuses.register(status)

    create_notification(favourite)
    increment_statistics

    favourite
  end

  private

  def create_notification(favourite)
    status = favourite.status

    if status.account.local?
      LocalNotificationWorker.perform_async(status.account_id, favourite.id, FavouriteEntry::ACTIVITY_TYPE, 'favourite')
    elsif status.account.activitypub?
      ActivityPub::DeliveryWorker.perform_async(build_json(favourite), favourite.account_id, status.account.inbox_url)
    end
  end

  def increment_statistics
    ActivityTracker.increment('activity:interactions')
  end

  def build_json(favourite)
    serialize_payload(favourite, ActivityPub::LikeSerializer).to_json
  end
end
