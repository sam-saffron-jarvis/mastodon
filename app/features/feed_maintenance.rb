# frozen_string_literal: true

module FeedMaintenance
  BATCH_SIZE = 1_000

  def self.home_members(account_id)
    return enum_for(__method__, account_id) unless block_given?

    query = Queries::HomeMembers
    binds = { account_id:, limit: BATCH_SIZE }
    loop do
      page = Account.read { |db| query.call(db, **binds) }
      page.each { |member| yield member }
      break if page.size < BATCH_SIZE

      query = Queries::HomeMembers.variant(:before)
      binds[:before_id] = page.last.follow_id
    end
  end

  def self.own_posts(account_id, limit:, after_id: nil, changes: nil)
    parts = []
    parts << :posts if changes == [:post]
    parts << :boosts if changes == [:reblog]
    parts << :after if after_id
    binds = { account_id:, limit:, after_id: }.compact
    Status.read { |db| Queries::OwnPosts.variant(*parts).call(db, **binds) }
  end

  def self.candidates(account_id, limit:, after_id:)
    query = after_id ? Queries::Candidates.variant(:after) : Queries::Candidates
    binds = { account_id:, limit:, after_id: }.compact
    Status.read { |db| query.call(db, **binds) }
  end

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
