# frozen_string_literal: true

class AuthorizeFollowService < BaseService
  include Payloadable

  def call(source_account, target_account, **options)
    if options[:skip_follow_request]
      follow_request = FollowRequests.build(account: source_account, target_account: target_account, uri: options[:follow_request_uri])
    else
      follow_request = FollowRequests.find_pair!(source_account, target_account)
      follow_request = FollowRequests.authorize!(follow_request) || raise(Mastodon::Persistence::RecordNotFound)
    end

    create_notification(follow_request) if !source_account.local? && source_account.activitypub?
    follow_request
  end

  private

  def create_notification(follow_request)
    ActivityPub::DeliveryWorker.perform_async(build_json(follow_request), follow_request.target_account_id, follow_request.account.inbox_url)
  end

  def build_json(follow_request)
    serialize_payload(follow_request, ActivityPub::AcceptFollowSerializer).to_json
  end
end
