# frozen_string_literal: true

class ActivityPub::Forwarder
  def initialize(account, original_json, status)
    @json    = original_json
    @account = account
    @status  = status
  end

  def forwardable?
    (@json['signature'].present? || @json['proof'].present?) && @status.distributable?
  end

  def forward!
    ActivityPub::LowPriorityDeliveryWorker.push_bulk(inboxes, limit: 1_000) do |inbox_url|
      [payload, signature_account_id, inbox_url]
    end
  end

  private

  def payload
    @payload ||= JSON.generate(@json)
  end

  def reblogged_by_account_ids
    @reblogged_by_account_ids ||= Status.read do |db|
      StatusGraphQueries::LocalRebloggerAccountIdsForStatus.call(db, status_id: @status.id).map(&:account_id)
    end
  end

  def quoted_by_account_ids
    @quoted_by_account_ids ||= Status.read do |db|
      Quotes::Queries::LocalQuoteAccountIdsForQuotedStatus.call(db, quoted_status_id: @status.id).map(&:account_id)
    end
  end

  def shared_by_account_ids
    reblogged_by_account_ids + quoted_by_account_ids
  end

  def signature_account_id
    @signature_account_id ||= if in_reply_to_local?
                                in_reply_to.account_id
                              else
                                shared_by_account_ids.first
                              end
  end

  def inboxes
    @inboxes ||= begin
      arr  = inboxes_for_followers_of_shared_by_accounts
      arr += inboxes_for_followers_of_replied_to_account if in_reply_to_local?
      arr -= [@account.preferred_inbox_url]
      arr.uniq!
      arr
    end
  end

  def inboxes_for_followers_of_shared_by_accounts
    follower_inboxes(shared_by_account_ids)
  end

  def inboxes_for_followers_of_replied_to_account
    follower_inboxes([in_reply_to.account_id])
  end

  def follower_inboxes(target_account_ids)
    return [] if target_account_ids.empty?

    urls = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      Posting::Federation::Queries::FollowerInboxes.call(db, target_account_ids:)
    end
    DeliveryFailureTracker.without_unavailable(urls)
  end

  def in_reply_to
    @status.thread
  end

  def in_reply_to_local?
    @status.thread&.account&.local?
  end
end
