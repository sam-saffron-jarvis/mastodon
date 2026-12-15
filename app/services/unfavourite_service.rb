# frozen_string_literal: true

class UnfavouriteService < BaseService
  include Payloadable

  def call(account, status)
    favourite = FavouriteRepository.find(account_id: account.id, status_id: status.id)
    raise Mastodon::Persistence::RecordNotFound unless favourite

    favourite.status = status
    removed = FavouriteRepository.destroy(favourite, account:, status:) do |entry|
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
