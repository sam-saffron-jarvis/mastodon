# frozen_string_literal: true

class PurgeDomainService < BaseService
  def call(domain)
    @domain = domain

    purge_relationship_severance_events!
    purge_accounts!
    purge_emojis!

    Instance.refresh
  end

  def purge_relationship_severance_events!
    RelationshipSeveranceEvent.mark_domain_purged!(@domain)
  end

  def purge_accounts!
    AccountMaintenance.remote_batches(domain: @domain).lazy.flat_map(&:itself).each do |account|
      DeleteAccountService.new.call(account, reserve_username: false, skip_side_effects: true)
    end
  end

  def purge_emojis!
    CustomEmoji.remote.where(domain: @domain).find_each(&:destroy)
  end
end
