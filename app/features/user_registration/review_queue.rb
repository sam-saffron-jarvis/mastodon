# frozen_string_literal: true

module UserRegistration::ReviewQueue
  BATCH_SIZE = 1_000

  class << self
    def pending_count
      read { |db| UserRegistration::Queries::PendingRegistrationCount.call(db) }
    end

    def count_created(from:, through:)
      read { |db| UserRegistration::Queries::RegistrationCountBetween.call(db, from:, through:) }
    end

    # Approving a registration runs User validation and effects. These callers
    # need writable records; the notice scheduler below needs only IDs.
    def oldest_pending(limit:)
      read { |db| UserRegistration::Queries::OldestPendingRegistrations.call(db, limit:) }.map { |row| User.instantiate(row.user_attributes) }
    end

    def each_pending
      return enum_for(__method__) unless block_given?

      each_batch(UserRegistration::Queries::PendingRegistrationBatch, after_id: nil) do |row|
        yield User.instantiate(row.user_attributes)
      end
    end

    def each_notice(after_id:)
      return enum_for(__method__, after_id:) unless block_given?

      each_batch(UserRegistration::Queries::PendingRegistrationNotices, after_id:) { |row| yield row }
    end

    private

    def each_batch(query, after_id:)
      loop do
        rows = read { |db| query.call(db, after_id:, limit: BATCH_SIZE) }
        rows.each { |row| yield row }
        break if rows.size < BATCH_SIZE

        after_id = rows.last.id
      end
    end

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end
  end
end
