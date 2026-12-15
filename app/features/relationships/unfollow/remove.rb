# frozen_string_literal: true

module Relationships::Unfollow::Remove
  def self.call(follower, followee, skip_unmerge: false)
    follow = ::Follow.find_pair(follower, followee)
    return unless follow

    # The database cascades list memberships on delete. Read their IDs first
    # and publish only if this transaction actually removed the edge.
    list_ids = Lists::List.owned_ids_with_member(follower.id, followee.id) unless skip_unmerge
    follow.destroy! { yield follow, list_ids if block_given? }
  end
end
