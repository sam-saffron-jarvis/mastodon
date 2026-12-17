# frozen_string_literal: true

class RejectFollowService < BaseService
  include Payloadable

  def call(source_account, target_account)
    follow_request = FollowRequests.find_pair!(source_account, target_account)
    FollowRequests.destroy!(follow_request) || raise(Mastodon::Persistence::RecordNotFound)
    if !source_account.local? && source_account.activitypub?
      ApplicationRecord.current_transaction.after_commit { create_notification(follow_request) }
    end
    follow_request
  end

  private

  def create_notification(follow_request)
    ActivityPub::DeliveryWorker.perform_async(build_json(follow_request), follow_request.target_account_id, follow_request.account.inbox_url)
  end

  def build_json(follow_request)
    serialize_payload(follow_request, ActivityPub::RejectFollowSerializer).to_json
  end
end
