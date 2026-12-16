# frozen_string_literal: true

# Explicit source for poll serialization on the direct grouped index and
# ordinary typed account-status pages. The owner, emoji misses and ballots
# are resolved in the rendering role, not on the connection that selected
# the page and its poll options.
module GroupedNotificationPollReads
  def self.with(connection_owner:, &block)
    return Qsql.source.with(connection_owner: ApplicationRecord, &block) if Mastodon::QsqlRuntime.ar_free?

    pool = ApplicationRecord.connection_pool
    if connection_owner == ApplicationRecord && ApplicationRecord.current_shard == :default && !pool.active_connection?&.transaction_open?
      HomeTimelineDatabase.with(&block)
    else
      Qsql.source.with(connection_owner: ApplicationRecord, &block)
    end
  end
end
