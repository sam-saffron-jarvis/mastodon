# frozen_string_literal: true

class RemoveDomainsFromFollowersService < BaseService
  include Payloadable

  def call(source_account, target_domains)
    rows = Follow.read do |db|
      Relationships::Follows::Queries::ForFollowerDomains.call(db, account_id: source_account.id, domains: target_domains)
    end
    rows.each do |row|
      follow = Follow.instantiate(row.to_h)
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
