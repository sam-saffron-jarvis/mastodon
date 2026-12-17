# frozen_string_literal: true

module OAuthTokens::Retention
  BATCH_SIZE = 1_000

  def self.purge(now: Time.now.utc)
    drain(OAuthTokens::Retention::Queries::DeleteExpired, now:)
    drain(OAuthTokens::Retention::Queries::DeleteRevoked, now:)
  end

  def self.erase_old_ips(before:)
    drain(OAuthTokens::Retention::Queries::ClearLastUsedIp, before:)
  end

  def self.drain(query, **bounds)
    loop do
      changed = Mastodon::Persistence.with_pg_errors do
        Qsql.source.with(connection_owner: ApplicationRecord) do |db|
          query.call(db, **bounds, batch_size: BATCH_SIZE)
        end
      end
      break if changed < BATCH_SIZE
    end
  end
  private_class_method :drain
end
