# frozen_string_literal: true

class FavouriteService < BaseService
  include Authorization
  include Payloadable

  # Favourite a status and notify its author.
  def call(account, status)
    authorize_with account, status, :favourite?

    # A hit is keyed to the requested status. Creation normalizes a boost
    # to its original; a pre-existing original is then a validation error.
    favourite = FavouriteRepository.find(account_id: account.id, status_id: status.id)
    return favourite if favourite

    FavouriteRepository.create!(account:, status:) do |created|
      Trends.statuses.register(status)
      create_notification(created)
      ActivityTracker.increment('activity:interactions')
    end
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

  def build_json(favourite)
    serialize_payload(favourite, ActivityPub::LikeSerializer).to_json
  end
end
