# frozen_string_literal: true

class UnfollowService < BaseService
  include Payloadable
  include Redisable
  include Lockable

  # Unfollow and notify the remote user
  # @param [Account] follower Where to unfollow from
  # @param [Account] followee Which to unfollow
  # @param [Hash] options
  # @option [Boolean] :skip_unmerge
  def call(follower, followee, options = {})
    with_redis_lock("relationship:#{[follower.id, followee.id].sort.join(':')}") do
      Relationships::Unfollow::Remove.call(follower, followee, skip_unmerge: options[:skip_unmerge]) do |follow, list_ids|
        publish_unfollow(follow, follower, followee, list_ids)
      end || undo_follow_request!(follower, followee)
    end
  end

  private

  def publish_unfollow(follow, follower, followee, list_ids)
    if followee.local? && follower.remote? && follower.activitypub?
      send_reject_follow(follow)
    elsif followee.remote? && followee.activitypub?
      send_undo_follow(follow)
    end

    if list_ids
      UnmergeWorker.perform_async(followee.id, follower.id, 'home')
      UnmergeWorker.push_bulk(list_ids) do |list_id|
        [followee.id, list_id, 'list']
      end
    end
  end

  def undo_follow_request!(follower, followee)
    follow_request = FollowRequests.find_pair(follower.id, followee.id)
    return unless follow_request
    return unless FollowRequests.destroy!(follow_request)

    send_undo_follow(follow_request) unless followee.local?

    follow_request
  end

  def send_undo_follow(follow)
    ActivityPub::DeliveryWorker.perform_async(build_json(follow), follow.account_id, follow.target_account.inbox_url)
  end

  def send_reject_follow(follow)
    ActivityPub::DeliveryWorker.perform_async(build_reject_json(follow), follow.target_account_id, follow.account.inbox_url)
  end

  def build_json(follow)
    serialize_payload(follow, ActivityPub::UndoFollowSerializer).to_json
  end

  def build_reject_json(follow)
    serialize_payload(follow, ActivityPub::RejectFollowSerializer).to_json
  end
end
