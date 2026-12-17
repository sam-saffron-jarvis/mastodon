# frozen_string_literal: true

class ActivityPub::Activity::Like < ActivityPub::Activity
  def perform
    original_status = status_from_uri(object_uri)

    return if original_status.nil? || !original_status.account.local? || delete_arrived_first?(@json['id']) || @account.favourited?(original_status)

    FavouriteRepository.create!(account: @account, status: original_status) do |favourite|
      LocalNotificationWorker.perform_async(original_status.account_id, favourite.id, FavouriteEntry::ACTIVITY_TYPE, 'favourite')
      Trends.statuses.register(original_status)
    end
  end
end
