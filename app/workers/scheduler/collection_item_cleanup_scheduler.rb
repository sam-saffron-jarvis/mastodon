# frozen_string_literal: true

class Scheduler::CollectionItemCleanupScheduler
  include Sidekiq::Worker

  BATCH_SIZE = 500
  RETENTION_PERIOD = 24.hours

  sidekiq_options retry: 0, lock: :until_executed, lock_ttl: 1.day.to_i

  def perform
    cutoff = RETENTION_PERIOD.ago
    states = %w(rejected revoked).map { |state| CollectionItem::STATES.index(state) }
    after_id = 0

    loop do
      rows = CollectionItem.read do |db|
        FeaturedCollections::Queries::ExpiredCollectionItems.call(db, states:, cutoff:, after_id:, limit: BATCH_SIZE)
      end
      rows.group_by(&:collection_id).each do |collection_id, candidates|
        remove_expired(collection_id, candidates, states, cutoff)
      end
      break if rows.size < BATCH_SIZE

      after_id = rows.last.id
    end
  end

  private

  def remove_expired(collection_id, candidates, states, cutoff)
    # Don't lock candidates during discovery. Other membership operations acquire
    # the parent first, so take the same lock and recheck eligibility underneath it.
    CollectionItem.write do |db|
      next unless FeaturedCollections::Queries::LockCollectionMembership.call(db, collection_id:)

      deleted = candidates.sum do |candidate|
        item = FeaturedCollections::Queries::MemberById.call(db, collection_id:, id: candidate.id)
        if item && states.include?(item.state) && item.updated_at < cutoff
          FeaturedCollections::Queries::DeleteCollectionItem.call(db, collection_id:, id: item.id)
        else
          0
        end
      end
      FeaturedCollections::Queries::IncrementCollectionItemCount.call(db, collection_id:, delta: -deleted) if deleted.positive?
    end
  end
end
