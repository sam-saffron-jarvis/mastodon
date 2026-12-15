# frozen_string_literal: true

module Relationships::Follows::Audience
  Queries = Relationships::Follows::Queries

  module_function

  def follower_count(account_id, local: false)
    query = local ? Queries::FollowerCount.variant(:local) : Queries::FollowerCount
    Account.read { |db| query.call(db, account_id:) }
  end

  def following_count(account_id)
    Account.read { |db| Queries::FollowingCount.call(db, account_id:) }
  end

  def follower_batches(account_id, local: false)
    batches(Queries::FollowerBatch, account_id, local ? [:local] : [])
  end

  def following_batches(account_id)
    batches(Queries::FollowingBatch, account_id, [])
  end

  def local_follower(account_id, available: false)
    query = Queries::LocalFollower
    query = query.variant(:available) if available
    row = Account.read { |db| query.call(db, account_id:) }
    Account.instantiate(row.account_attributes) if row
  end

  def mentioned_followers(account_id, ids)
    return [] if ids.empty?

    rows = Account.read { |db| Queries::MentionedFollowers.call(db, account_id:, ids:) }
    rows.map { |row| Account.instantiate(row.account_attributes) }
  end

  def inboxes(account_id)
    urls = Account.read { |db| AccountReachQueries::FollowerInboxes.call(db, account_id:) }
    DeliveryFailureTracker.without_unavailable(urls.compact)
  end

  def batches(query, account_id, parts)
    Enumerator.new do |out|
      before_id = nil
      loop do
        binds = { account_id:, limit: 1_000 }
        binds[:before_id] = before_id if before_id
        statement = before_id ? query.variant(*parts, :before) : query.variant(*parts)
        rows = Account.read { |db| statement.call(db, **binds) }
        break if rows.empty?

        out << rows.map { |row| Account.instantiate(row.account_attributes) }
        break if rows.size < binds[:limit]

        before_id = rows.last.follow_id
      end
    end
  end
  private_class_method :batches
end
