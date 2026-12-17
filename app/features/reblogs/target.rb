# frozen_string_literal: true

module Reblogs::Target
  # The caller's supplied status is the snapshot being validated. When only
  # its ID is available, determine whether it's a kept boost without loading
  # a second Status just to get its original's ID.
  def self.redirect_id(reblog_id, target:)
    return target.reblog_of_id if target

    id = Status.cast_id(reblog_id)
    Status.read { |db| Reblogs::Queries::OriginalIdForKeptBoost.call(db, id:) } if id
  end

  def self.taken?(account_id:, reblog_of_id:, excluding:)
    return false unless account_id && reblog_of_id

    Status.read do |db|
      Reblogs::Queries::ReblogExists.call(db, account_id:, reblog_of_id:, exclude_id: excluding || 0)
    end
  end
end
