# frozen_string_literal: true

class AccountRelationshipsPresenter
  class Target < ActiveModelSerializers::Model
    attributes :id, :domain
  end

  KINDS = Relationships::Reads::KINDS

  attr_reader(*KINDS, :domain_blocking)

  def initialize(accounts, current_account_id, **options)
    @accounts = accounts.to_a
    @current_account_id = current_account_id
    @maps = KINDS.index_with { {} }
    @blocks_by_domain = {}

    account_keys = @accounts.map(&:id).uniq.index_by { |id| relationship_cache_key(id) }
    domain_keys = @accounts.filter_map(&:domain).uniq.index_by { |domain| domain_cache_key(domain) }
    Rails.cache.read_multi(*account_keys.keys, *domain_keys.keys).each do |key, value|
      if account_keys.delete(key)
        @maps.deep_merge!(value)
      else
        @blocks_by_domain[domain_keys.delete(key)] = value
      end
    end

    ids = account_keys.values
    domains = domain_keys.values
    maps, blocked_domains = Relationships::Reads.between_accounts(@current_account_id, ids, domains)
    @maps.deep_merge!(maps)
    blocked_domains.each { |domain| @blocks_by_domain[domain] = true }
    @domain_blocking = @accounts.to_h { |account| [account.id, @blocks_by_domain[account.domain]] }

    cache_uncached!(ids, domains)

    KINDS.each do |kind|
      instance_variable_set(:"@#{kind}", @maps.fetch(kind).merge(options.fetch(:"#{kind}_map", {}) || {}))
    end
    @domain_blocking.merge!(options[:domain_blocking_map] || {})
  end

  private

  def cache_uncached!(ids, domains)
    entries = ids.to_h do |id|
      [relationship_cache_key(id), @maps.transform_values { |map| { id => map[id] } }]
    end
    domains.each { |domain| entries[domain_cache_key(domain)] = @blocks_by_domain[domain] }
    Rails.cache.write_multi(entries, expires_in: 1.day) unless entries.empty?
  end

  def domain_cache_key(domain)
    ['exclude_domains', @current_account_id, domain]
  end

  def relationship_cache_key(account_id)
    ['relationships', @current_account_id, account_id]
  end
end
