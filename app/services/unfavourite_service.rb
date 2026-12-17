# frozen_string_literal: true

class UnfavouriteService < BaseService
  include Payloadable

  def call(account, status)
    removed = FavouriteRepository.remove_for_pair(account, status) do |entry|
      create_notification(entry) if !status.account.local? && status.account.activitypub?
    end
    removed || raise(Mastodon::Persistence::RecordNotFound)
  end

  private

  def create_notification(favourite)
    status = favourite.status
    ActivityPub::DeliveryWorker.perform_async(build_json(favourite), favourite.account_id, status.account.inbox_url)
  end

  def build_json(favourite)
    serialize_payload(favourite, ActivityPub::UndoLikeSerializer).to_json
  end
end
