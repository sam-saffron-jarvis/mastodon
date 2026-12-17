# frozen_string_literal: true

module UserRegistration::Retention
  EXPIRY_BATCH_SIZE = 1_000

  def self.expire_unconfirmed(before:)
    cutoff = before.to_time.getutc.floor(6)
    after_id = nil
    loop do
      expired = Qsql.source.transaction(connection_owner: ApplicationRecord) do |db|
        rows = UserRegistration::Queries::LockExpiredRegistrations.call(db, cutoff:, after_id:, limit: EXPIRY_BATCH_SIZE)
        next rows if rows.empty?

        # Recheck ownership after any account lock wait. A concurrent
        # reattachment must not cause a still-owned account to be deleted.
        ownership = UserRegistration::Queries::RegistrationOwnerCounts.call(db, account_ids: rows.map(&:account_id))
        account_ids = ownership.filter_map { |row| row.account_id if row.owner_count == 1 }
        if account_ids.any?
          AccountModerationNoteQueries::DeleteForTargetAccounts.call(db, target_account_ids: account_ids)
          account_ids.each { |account_id| AccountQueries::Delete.call(db, id: account_id) }
        end
        rows
      end
      break if expired.size < EXPIRY_BATCH_SIZE

      after_id = expired.last.id
    end
  end

  def self.erase_inactive_signup_ips(before:)
    max_id = (2**63) - 1
    loop do
      ids = Mastodon::Persistence.with_pg_errors do
        Qsql.source.with(connection_owner: ApplicationRecord) do |db|
          batch = UserRegistration::Queries::InactiveSignupIpBatch.call(db, cutoff: before, max_id:)
          if batch.any?
            UserRegistration::Queries::EraseInactiveSignupIps.call(db, ids: batch, cutoff: before, erased_at: Time.current.floor(6))
          end
          batch
        end
      end
      break if ids.empty?

      max_id = ids.last - 1
    end
  end
end
