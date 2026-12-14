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
    # Match the lazy belongs-to read's Rails query cache, including repeated
    # owners across polls. Do not cache votes or use a page-wide snapshot.
    row = Account.connection_pool.query_cache.compute_if_absent([self, id]) do
      with(connection_owner: Account) { |db| NativeNotificationQueries::PollOwner.call(db, id:) } || MISSING_OWNER
    end
    row unless row.equal?(MISSING_OWNER)
  end

  def self.with(connection_owner:, &block)
    pool = connection_owner.connection_pool
    if pool.equal?(ApplicationRecord.connection_pool) && connection_owner.current_shard == :default && !pool.active_connection?&.transaction_open?
      HomeTimelineDatabase.with(connection_owner:, &block)
    else
      Qsql.source.with(connection_owner:, &block)
    end
  end
end
