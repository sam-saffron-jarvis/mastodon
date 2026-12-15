# frozen_string_literal: true

class AuthorizeFollowService < BaseService
  include Payloadable

  def call(source_account, target_account, notify_recipient: false)
    approve(FollowRequests.find_pair!(source_account, target_account), notify_recipient:)
  end

  def approve(follow_request, notify_recipient: false)
    approval = FollowRequests.authorize!(follow_request) || raise(Mastodon::Persistence::RecordNotFound)
    request = approval.request

    ApplicationRecord.current_transaction.after_commit do
      deliver_accept(request)
      LocalNotificationWorker.perform_async(request.target_account_id, approval.follow_id, 'Follow', 'follow') if notify_recipient
    end
    request
  end

  def reply_to_existing_follow(source_account, target_account, uri:)
    request = FollowRequests.build(account: source_account, target_account:, uri:)
    ApplicationRecord.current_transaction.after_commit { deliver_accept(request) }
  end

  private

  def deliver_accept(follow_request)
    return if follow_request.account.local? || !follow_request.account.activitypub?

    ActivityPub::DeliveryWorker.perform_async(build_json(follow_request), follow_request.target_account_id, follow_request.account.inbox_url)
  end

  def build_json(follow_request)
    serialize_payload(follow_request, ActivityPub::AcceptFollowSerializer).to_json
  end
end
