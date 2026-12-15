# frozen_string_literal: true

class ActivityPub::MoveDistributionWorker
  include Sidekiq::Worker
  include Payloadable

  sidekiq_options queue: 'push'

  def perform(migration_id)
    @migration = AccountMigration.delivery_record(migration_id)
    return true unless @migration

    @account = @migration.account

    ActivityPub::DeliveryWorker.push_bulk(inboxes, limit: 1_000) do |inbox_url|
      [signed_payload, @account.id, inbox_url]
    end

    ActivityPub::DeliveryWorker.push_bulk(Relay.enabled.for_account(@account.id).pluck(:inbox_url)) do |inbox_url|
      [signed_payload, @account.id, inbox_url]
    end
  rescue Mastodon::Persistence::RecordNotFound
    true
  end

  private

  def inboxes
    @inboxes ||= begin
      urls = Account.read do |db|
        MoveDistributionQueries::FollowerInboxes.call(db, account_id: @account.id) +
          MoveDistributionQueries::BlockerInboxes.call(db, account_id: @account.id)
      end.uniq
      DeliveryFailureTracker.without_unavailable(urls)
    end
  end

  def signed_payload
    @signed_payload ||= serialize_payload(@migration, ActivityPub::MoveSerializer, signer: @account).to_json
  end
end
