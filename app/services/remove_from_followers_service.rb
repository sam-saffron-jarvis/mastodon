# frozen_string_literal: true

class RemoveFromFollowersService < BaseService
  include Payloadable

  def call(source_account, target_accounts)
    Follow.each_incoming_from(source_account.id, target_accounts) do |follow|
      follow.destroy do
        create_notification(follow) if source_account.local? && follow.account&.activitypub? && !follow.account.local?
      end
    end
  end

  private

  def create_notification(follow)
    ActivityPub::DeliveryWorker.perform_async(build_json(follow), follow.target_account_id, follow.account.inbox_url)
  end

  def build_json(follow)
    serialize_payload(follow, ActivityPub::RejectFollowSerializer).to_json
  end
end
