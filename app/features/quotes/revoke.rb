# frozen_string_literal: true

class Quotes::Revoke
  include Payloadable

  def self.call(quote)
    new(quote).call
  end

  def initialize(quote)
    @quote = quote
    @account = quote.quoted_account
  end

  def call
    @quote.reject!
    ApplicationRecord.current_transaction.after_commit do
      distribute_update!
      distribute_stamp_deletion!
    end
  end

  private

  def distribute_update!
    return unless @quote.status_id

    DistributionWorker.perform_async(@quote.status_id, { 'update' => true })
  end

  def distribute_stamp_deletion!
    # A deleted target has already been federated and cannot be serialized
    # as the interaction target in a Delete QuoteAuthorization activity.
    return unless @quote.quoted_status

    ActivityPub::DeliveryWorker.push_bulk(inboxes, limit: 1_000) do |inbox_url|
      [signed_activity_json, @account.id, inbox_url]
    end
  end

  def inboxes
    [@quote.status, @quote.quoted_status].compact.flat_map { |status| StatusReachFinder.new(status, unsafe: true).inboxes }.uniq
  end

  def signed_activity_json
    @signed_activity_json ||= serialize_payload(@quote, ActivityPub::DeleteQuoteAuthorizationSerializer, signer: @account, always_sign: true, force_approval_id: true).to_json
  end
end
