# frozen_string_literal: true

class Scheduler::CollectionItemCleanupScheduler
  include Sidekiq::Worker

  RETENTION_PERIOD = 24.hours

  sidekiq_options retry: 0, lock: :until_executed, lock_ttl: 1.day.to_i

  def perform
    cutoff = RETENTION_PERIOD.ago
    states = %w(rejected revoked).map { |state| CollectionItem::STATES.index(state) }
    loop do
      size = CollectionItem.write do |db|
        rows = FeaturedCollections::Queries::ExpiredCollectionItems.call(db, states:, cutoff:)
        rows.each { |row| FeaturedCollections::Queries::DeleteCollectionItem.call(db, id: row.id) }
        rows.map(&:collection_id).tally.each do |collection_id, count|
          FeaturedCollections::Queries::IncrementCollectionItemCount.call(db, collection_id:, delta: -count)
        end
        rows.size
      end
      break if size < 500
    end
  end
end
