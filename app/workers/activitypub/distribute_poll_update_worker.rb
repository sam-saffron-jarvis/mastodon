# frozen_string_literal: true

class ActivityPub::DistributePollUpdateWorker
  include Sidekiq::Worker
  include Payloadable

  sidekiq_options queue: 'push', lock: :until_executed, retry: 0

  def perform(status_id)
    @status  = Status.find(status_id)
    @account = @status.account

    return unless @status.preloadable_poll

    ActivityPub::DeliveryWorker.push_bulk(inboxes, limit: 1_000) do |inbox_url|
      [payload, @account.id, inbox_url]
    end

    relay! if relayable?
  rescue Mastodon::Persistence::RecordNotFound
    true
  end

  private

  def relayable?
    @status.public_visibility?
  end

  def inboxes
    return @inboxes if defined?(@inboxes)

    @inboxes = []
    @status.mentions.each do |mention|
      account = mention.account
      @inboxes << account.preferred_inbox_url if account && !account.local? && account.activitypub?
    end
    @status.reblogs.to_a.each do |reblog|
      account = reblog.account
      @inboxes << account.preferred_inbox_url if account && !account.local? && account.activitypub?
    end

    vote_accounts = PollVoteRepository.run(PollVoteQueries::VoterAccounts, poll_id: @status.preloadable_poll.id)
    accounts = Account.where(id: vote_accounts.uniq).index_by(&:id)
    vote_accounts.each do |id|
      account = accounts[id]
      @inboxes << account.preferred_inbox_url if account && !account.local? && account.activitypub?
    end

    unless @status.direct_visibility?
      @inboxes.concat(Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        PollNotifyQueries::FollowerInboxes.call(db, account_id: @account.id)
      end)
    end
    @inboxes.uniq!
    @inboxes.compact!
    @inboxes
  end

  def payload
    @payload ||= serialize_payload(@status, ActivityPub::UpdatePollSerializer, signer: @account).to_json
  end

  def relay!
    ActivityPub::DeliveryWorker.push_bulk(Relay.enabled.for_account(@account.id).pluck(:inbox_url)) do |inbox_url|
      [payload, @account.id, inbox_url]
    end
  end
end
