# frozen_string_literal: true

class UnblockDomainService < BaseService
  attr_accessor :domain_block

  def call(domain_block)
    @domain_block = domain_block
    process_retroactive_updates
    domain_block.destroy
  end

  def process_retroactive_updates
    accounts = DomainBlockAccounts.new(domain_block)

    accounts.apply(DomainBlockQueries::UnsilenceAccounts) unless domain_block.noop?
    accounts.apply(DomainBlockQueries::UnsuspendAccounts) if domain_block.suspend?
  end
end
