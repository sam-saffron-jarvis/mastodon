# frozen_string_literal: true

class DomainBlockAccounts
  def initialize(block)
    @domains = Instance.by_domain_and_subdomains(block.domain).pluck(:domain)
    @created_at = block.created_at
  end

  def apply(query)
    each_batch do |ids|
      DomainBlock.write { |db| query.call(db, ids:, domains: @domains, created_at: @created_at) }
    end
  end

  def each_suspended(&block)
    each_batch(:suspended_by_block, created_at: @created_at) do |ids|
      Account.where(id: ids).each do |account|
        block.call(account) if @domains.include?(account.domain) && account.suspended_at == @created_at
      end
    end
  end

  private

  def each_batch(*parts, **binds)
    return if @domains.empty?

    after_id = 0
    query = DomainBlockQueries::DomainAccounts.variant(*parts)
    loop do
      ids = DomainBlock.read { |db| query.call(db, domains: @domains, after_id:, **binds) }
      break if ids.empty?

      yield ids
      after_id = ids.last
    end
  end
end
