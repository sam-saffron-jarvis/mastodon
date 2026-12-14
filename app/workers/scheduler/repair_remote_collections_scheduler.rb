# frozen_string_literal: true

# TODO: Remove in the next version
class Scheduler::RepairRemoteCollectionsScheduler
  include Sidekiq::Worker
  include JsonLdHelper
  include Redisable

  sidekiq_options retry: 0, lock: :until_executed, lock_ttl: 1.day.to_i

  def perform
    max_id = Collection.read { |db| CollectionMaintenanceQueries::MaxId.call(db) }
    last_known_good = redis.get('remote_collection_repair:last_known_good')

    query = CollectionMaintenanceQueries::AffectedRemoteCollections
    binds = {}
    if last_known_good.present?
      query = query.variant(:before_id)
      binds[:before_id] = last_known_good.to_i
    end
    rows = Collection.read { |db| query.call(db, **binds) }

    successful = true
    rows.each do |row|
      collection = Collection.instantiate(row.to_h.stringify_keys)
      json = fetch_resource(collection.uri)
      if json.nil? || !json.is_a?(Hash) || !json.key?('attributedTo')
        successful = false
        next
      end

      account = Account.find_by(uri: json['attributedTo'])
      account ||= ActivityPub::FetchRemoteAccountService.new.call(json['attributedTo'])
      if account.nil?
        successful = false
        next
      end

      collection.update(account:)
    end

    redis.set('remote_collection_repair:last_known_good', max_id.to_s) if successful
  end
end
