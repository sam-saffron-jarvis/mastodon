# frozen_string_literal: true

class Vacuum::FeedsVacuum
  def perform
    vacuum_inactive_home_feeds!
    vacuum_inactive_list_feeds!
  end

  private

  def vacuum_inactive_home_feeds!
    inactive_users.select(:id, :account_id).in_batches do |users|
      feed_manager.clean_feeds!(:home, users.pluck(:account_id))
    end
  end

  def vacuum_inactive_list_feeds!
    inactive_list_ids.each_slice(1_000) do |list_ids|
      feed_manager.clean_feeds!(:list, list_ids)
    end
  end

  def inactive_users
    User.confirmed.not_signed_in_recently
  end

  def inactive_list_ids
    ListQueries.db do |db|
      ListQueries::InactiveFeedIds.call(db, cutoff: User::ACTIVE_DURATION.ago)
    end
  end

  def feed_manager
    FeedManager.instance
  end
end
