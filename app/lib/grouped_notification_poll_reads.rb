# frozen_string_literal: true

# Explicit source for poll serialization on the direct grouped index and
# ordinary typed account-status pages. The owner, emoji misses and ballots
# are resolved in the rendering role, not on the connection that selected
# the page and its poll options.
module GroupedNotificationPollReads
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
