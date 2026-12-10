# frozen_string_literal: true

class NativeAccountRelationshipsPresenter < AccountRelationshipsPresenter
  Queries = NativePolledReadQueries
  BOOLEAN_KINDS = %i(followed_by blocking blocked_by requested_by endorsed).freeze
  KINDS = (BOOLEAN_KINDS + %i(following muting requested account_note)).freeze

  def self.targets(ids, with_suspended:, direct: false)
    return [] if ids.empty?

    query = with_suspended ? Queries::RelationshipTargets : Queries::RelationshipTargets.variant(:without_suspended)
    rows = with_database(direct) { |db| query.call(db, ids:) }
    rows.map { |row| Account.instantiate('id' => row.id, 'domain' => row.domain) }
  end

  def self.with_database(direct, &block)
    if direct
      HomeTimelineDatabase.with(connection_owner: Account, &block)
    else
      Qsql.with(&block)
    end
  end

  def self.maps(rows)
    KINDS.index_with { {} }.tap do |results|
      rows.each do |row|
        BOOLEAN_KINDS.each { |kind| results[kind][row.id] = true if row.public_send(kind) }
        results[:following][row.id] = { reblogs: row.show_reblogs, notify: row.notify, languages: row.languages } if row.following
        results[:muting][row.id] = { notifications: row.hide_notifications, expires_at: row.expires_at&.in_time_zone } if row.muting
        results[:requested][row.id] = { reblogs: row.requested_reblogs, notify: row.requested_notify, languages: row.requested_languages } if row.requested
        results[:account_note][row.id] = { comment: row.comment } if row.comment
      end
    end
  end

  def initialize(accounts, current_account_id, direct: false)
    @direct = direct
    super(accounts, current_account_id)
  end

  private

  def cached
    return @cached if defined?(@cached)

    @cached = KINDS.index_with { {} }
    @blocks_by_domain = {}
    account_keys = @account_ids.uniq.index_by { |id| relationship_cache_key(id) }
    domain_keys = @accounts.filter_map(&:domain).uniq.index_by { |domain| domain_cache_key(domain) }
    Rails.cache.read_multi(*account_keys.keys, *domain_keys.keys).each do |key, value|
      if account_keys.delete(key)
        @cached.deep_merge!(value)
      else
        @blocks_by_domain[domain_keys.delete(key)] = value
      end
    end
    @uncached_account_ids = account_keys.values
    @uncached_domains = domain_keys.values
    @cached
  end

  def cold_map(kind)
    cold_relationships.fetch(kind)
  end

  def domain_blocking_map
    # Cache nil for a miss in the database, as the stock presenter does.
    to_cache = @uncached_domains.to_h { |domain| [domain_cache_key(domain), @blocks_by_domain[domain]] }
    Rails.cache.write_multi(to_cache, expires_in: 1.day)
    @accounts.to_h { |account| [account.id, @blocks_by_domain[account.domain]] }
  end

  def cold_reads
    return [[], []] if @uncached_account_ids.empty? && @uncached_domains.empty?

    viewer_id = @current_account_id
    relationships, domain_blocks = self.class.with_database(@direct) do |db|
      db.pipeline do |batch|
        rows = batch.call(Queries::Relationships, viewer_id:, ids: @uncached_account_ids) if @uncached_account_ids.any?
        domains = batch.call(Queries::DomainBlocks, viewer_id:, domains: @uncached_domains) if @uncached_domains.any?
        [rows, domains]
      end
    end
    [relationships&.value || [], domain_blocks&.value || []]
  end

  def cold_relationships
    @cold_relationships ||= begin
      rows, blocked_domains = cold_reads
      blocked_domains.each { |domain| @blocks_by_domain[domain] = true }
      self.class.maps(rows)
    end
  end
end
