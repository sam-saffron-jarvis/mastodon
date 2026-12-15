# frozen_string_literal: true

class ExportSummary
  attr_reader :account, :counts

  def initialize(account)
    @account = account
    @counts = populate_counts
  end

  def total_blocks
    counts[:blocks]
  end

  def total_bookmarks
    counts[:bookmarks]
  end

  def total_custom_filters
    counts[:custom_filters]
  end

  def total_domain_blocks
    counts[:domain_blocks]
  end

  def total_followers
    account.followers_count
  end

  def total_follows
    account.following_count
  end

  def total_lists
    counts[:owned_lists]
  end

  def total_mutes
    counts[:muting]
  end

  def total_statuses
    account.statuses_count
  end

  def total_storage
    counts[:storage]
  end

  private

  def populate_counts
    totals = Qsql.with { |db| ExportSummaryQueries::Totals.call(db, account_id: account.id) }
    {
      blocks: totals.blocks,
      bookmarks: BookmarkRepository.count_for_account(account.id),
      custom_filters: FilterRepository.new(account).count,
      domain_blocks: totals.domain_blocks,
      owned_lists: Lists::List.owned_count(account.id),
      muting: totals.muting,
      storage: totals.storage,
    }
  end
end
