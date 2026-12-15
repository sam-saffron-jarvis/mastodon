# frozen_string_literal: true

class AccountReachFinder
  RECENT_LIMIT = 2_000
  STATUS_LIMIT = 200
  STATUS_SINCE = 2.days

  def initialize(account)
    @account = account
  end

  def inboxes
    (followers_inboxes + reporters_inboxes + recently_mentioned_inboxes + recently_followed_inboxes + recently_requested_inboxes + relay_inboxes).uniq
  end

  private

  def followers_inboxes
    Relationships::Follows::Audience.inboxes(@account.id)
  end

  def reporters_inboxes
    reporters = Account.read { |db| AccountReachQueries::Reporters.call(db, account_id: @account.id) }
    urls = reporters.filter_map { |row| row.shared_inbox_url.presence || row.inbox_url }.uniq
    DeliveryFailureTracker.without_unavailable(urls)
  end

  def recently_mentioned_inboxes
    recent_inboxes(AccountReachQueries::Mentioned, oldest_id: oldest_status_id, status_limit: STATUS_LIMIT)
  end

  def recently_followed_inboxes
    recent_inboxes(AccountReachQueries::Followed, since: recent_date_cutoff)
  end

  def recently_requested_inboxes
    recent_inboxes(AccountReachQueries::Requested, since: recent_date_cutoff)
  end

  def recent_inboxes(query, **binds)
    urls = Account.read { |db| query.call(db, account_id: @account.id, **binds) }
    DeliveryFailureTracker.without_unavailable(urls.compact).take(RECENT_LIMIT)
  end

  def relay_inboxes
    Relay.enabled.for_account(@account.id).pluck(:inbox_url)
  end

  def oldest_status_id
    Mastodon::Snowflake
      .id_at(recent_date_cutoff, with_random: false)
  end

  def recent_date_cutoff
    @account.suspended? && @account.suspension_origin_local? ? @account.suspended_at - STATUS_SINCE : STATUS_SINCE.ago
  end
end
