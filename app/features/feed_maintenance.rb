# frozen_string_literal: true

module FeedMaintenance
  BATCH_SIZE = 1_000

  def self.by_author(ids, account_id)
    Status.read { |db| Queries::ByAuthor.call(db, ids:, account_id:) }
  end

  def self.involving_account(ids, account_id)
    Status.read { |db| Queries::InvolvingAccount.call(db, ids:, account_id:) }
  end

  def self.only_from_tag(ids, tag_id, viewer_id)
    Status.read { |db| Queries::OnlyFromTag.call(db, ids:, tag_id:, viewer_id:) }
  end

  def self.active_account_count(cutoff)
    Account.read { |db| Queries::ActiveCount.call(db, cutoff:) }
  end

  def self.each_active_account_batch(cutoff)
    return enum_for(__method__, cutoff) unless block_given?

    query = Queries::ActivePage
    binds = { cutoff:, limit: BATCH_SIZE }
    loop do
      rows = Account.read { |db| query.call(db, **binds) }
      break if rows.empty?

      yield rows.map { |row| Account.instantiate(row.account_attributes) }
      break if rows.size < BATCH_SIZE

      query = Queries::ActivePage.variant(:after)
      binds[:after_id] = rows.last.id
    end
  end

  def self.known_home_feed_ids(ids, cutoff)
    return [] if ids.empty?

    Account.read { |db| Queries::KnownHomeFeedIds.call(db, ids:, cutoff:) }
  end
end
