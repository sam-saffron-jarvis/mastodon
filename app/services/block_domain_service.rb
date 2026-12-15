# frozen_string_literal: true

class BlockDomainService < BaseService
  attr_reader :domain_block

  def call(domain_block, update: false)
    @domain_block = domain_block
    @domain_block_event = nil
    @accounts = DomainBlockAccounts.new(domain_block)

    process_domain_block!
    process_retroactive_updates! if update
    notify_of_severed_relationships!
  end

  private

  def process_retroactive_updates!
    # If the domain block severity has been changed, undo the appropriate limitations
    @accounts.apply(DomainBlockQueries::UnsilenceAccounts) unless domain_block.silence?
    @accounts.apply(DomainBlockQueries::UnsuspendAccounts) unless domain_block.suspend?
  end

  def process_domain_block!
    if domain_block.silence?
      silence_accounts!
    elsif domain_block.suspend?
      suspend_accounts!
    end

    if domain_block.suspend?
      # Account images and attachments are already handled by `suspend_accounts!`
      PurgeCustomEmojiWorker.perform_async(blocked_domain)
    elsif domain_block.reject_media?
      DomainClearMediaWorker.perform_async(domain_block.id)
    end
  end

  def silence_accounts!
    @accounts.apply(DomainBlockQueries::SilenceAccounts)
  end

  def suspend_accounts!
    @accounts.apply(DomainBlockQueries::SuspendAccounts)

    @accounts.each_suspended do |account|
      DeleteAccountService.new.call(account, reserve_username: true, suspended_at: @domain_block.created_at, relationship_severance_event: domain_block_event)
    end
  end

  def notify_of_severed_relationships!
    return if @domain_block_event.nil?

    # find_in_batches and perform_bulk both default to batches of 1000
    @domain_block_event.affected_local_accounts.reorder(nil).find_in_batches do |accounts|
      notification_jobs_args = accounts.map do |account|
        event = AccountRelationshipSeveranceEvent.record_for_account!(account:, relationship_severance_event: @domain_block_event)
        [account.id, event.id, 'AccountRelationshipSeveranceEvent', 'severed_relationships']
      end

      LocalNotificationWorker.perform_bulk(notification_jobs_args)
    end
  end

  def blocked_domain
    domain_block.domain
  end

  def domain_block_event
    @domain_block_event ||= RelationshipSeveranceEvent.record_domain_block!(blocked_domain, initiated_by_account: false)
  end
end
