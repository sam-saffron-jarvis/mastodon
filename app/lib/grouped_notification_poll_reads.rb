# frozen_string_literal: true

# Explicit source for poll serialization on the direct grouped index and
# ordinary typed account-status pages. The owner, emoji misses and ballots
# are resolved in the rendering role, not on the connection that selected
# the page and its poll options.
module GroupedNotificationPollReads
  MISSING_OWNER = Object.new.freeze
  private_constant :MISSING_OWNER

  def self.poll_owner(poll)
    return yield if Mastodon::QsqlRuntime.ar_free? || !poll.respond_to?(:association)

    association = poll.association(:account)
    return yield if association.loaded? || association.reflection.has_scope? || !poll.account_id
    return yield if Account.current_scope || Account.global_current_scope || Account.default_scopes?

    id = poll.account_id
    pool = Account.respond_to?(:connection_pool) ? Account.connection_pool : nil
    return yield if pool.nil? || !pool.respond_to?(:query_cache)

    # Match the lazy belongs-to read's Rails query cache, including repeated
    # owners across polls. Do not cache votes or use a page-wide snapshot.
    row = pool.query_cache.compute_if_absent([self, id]) do
      with(connection_owner: Account) { |db| NativeNotificationQueries::PollOwner.call(db, id:) } || MISSING_OWNER
    end
    row unless row.equal?(MISSING_OWNER)
  end

  def self.with(connection_owner:, &block)
    return Qsql.source.with(connection_owner: ApplicationRecord, &block) if Mastodon::QsqlRuntime.ar_free?

    pool = connection_owner.respond_to?(:connection_pool) ? connection_owner.connection_pool : nil
    app_pool = ApplicationRecord.respond_to?(:connection_pool) ? ApplicationRecord.connection_pool : nil
    if pool && app_pool && pool.equal?(app_pool) && connection_owner.respond_to?(:current_shard) &&
       connection_owner.current_shard == :default && !pool.active_connection?&.transaction_open?
      HomeTimelineDatabase.with(connection_owner:, &block)
    else
      owner = Mastodon::QsqlRuntime.active_record_connection_owner?(connection_owner) ? connection_owner : ApplicationRecord
      Qsql.source.with(connection_owner: owner, &block)
    end
  end
end
