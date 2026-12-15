# frozen_string_literal: true

class AccountSuggestions::Source
  DEFAULT_LIMIT = 10
  MAX_LIMIT = 9_223_372_036_854_775_807

  # Explicit query-backed replacement for the old Account relation returned by
  # base_account_scope. It keeps the few relation methods callers use (limit,
  # where(id:), merge, pluck, Enumerable) while all SQL stays in named queries.
  class EligibleAccounts
    include Enumerable

    def initialize(source, account, ids: nil, limit: nil, empty: false)
      @source = source
      @account = account
      @ids = ids
      @limit = limit
      @empty = empty
    end

    def limit(value)
      self.class.new(@source, @account, ids: @ids, limit: value.nil? ? nil : value.to_i, empty: @empty)
    end

    def where(conditions = nil)
      return self if conditions.nil?

      attrs = conditions.to_h.symbolize_keys
      raise ArgumentError, "Unsupported Account condition: #{attrs.inspect}" unless attrs.keys == [:id]

      value = attrs[:id]
      ids = (value.is_a?(Array) ? value : [value]).filter_map do |id|
        ActiveModel::Type::Integer.new(limit: 8).cast(id)
      end
      return self.class.new(@source, @account, ids: [], limit: @limit, empty: true) if ids.empty?

      ids &= @ids if @ids
      self.class.new(@source, @account, ids: ids, limit: @limit, empty: @empty || ids.empty?)
    end

    def merge(other)
      return self unless other.respond_to?(:to_a)

      ids = other.to_a.map { |record| record.respond_to?(:id) ? record.id : record.to_i }
      where(id: ids)
    end

    def pluck(*columns)
      if columns.length == 1 && columns.first.to_s == 'id'
        ids
      else
        to_a.map do |record|
          columns.length == 1 ? record.public_send(columns.first) : columns.map { |column| record.public_send(column) }
        end
      end
    end

    def ids
      return [] if @empty || @ids == []

      @source.send(:eligible_account_ids, @account, ids: @ids, limit: @limit)
    end

    def to_a
      return [] if @empty || @ids == []

      @source.send(:eligible_accounts, @account, ids: @ids, limit: @limit)
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def size = to_a.size
    alias length size
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def include?(record) = to_a.include?(record)
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
  end

  def get(_account, **kwargs)
    raise NotImplementedError
  end

  protected

  def base_account_scope(account)
    EligibleAccounts.new(self, account)
  end

  def with_db(&block)
    Qsql.with(&block)
  end

  def eligible_ids(account, ids: nil, limit: nil)
    return [] if ids.is_a?(Array) && ids.empty?

    with_db do |db|
      NativeSuggestionQueries::EligibleIds.call(
        db,
        account_id: account.id,
        excluded_ids: excluded_account_ids(account),
        excluded_domains: excluded_domains(account),
        ids: ids || [],
        limit: normalize_limit(limit)
      )
    end
  end

  def eligible_accounts(account, ids: nil, limit: nil)
    return [] if ids.is_a?(Array) && ids.empty?

    rows = with_db do |db|
      NativeSuggestionQueries::EligibleAccounts.call(
        db,
        account_id: account.id,
        excluded_ids: excluded_account_ids(account),
        excluded_domains: excluded_domains(account),
        ids: ids || [],
        limit: normalize_limit(limit)
      )
    end
    rows.map { |row| Account.instantiate(row.account_attributes) }
  end

  def excluded_account_ids(account)
    Rails.cache.fetch("exclude_account_ids_for:#{account.id}") do
      with_db { |db| NativeSuggestionQueries::ExcludedIds.call(db, account_id: account.id) }
    end
  end

  def excluded_domains(account)
    Rails.cache.fetch("exclude_domains_for:#{account.id}") do
      with_db { |db| NativeSuggestionQueries::ExcludedDomains.call(db, account_id: account.id) }
    end
  end

  def normalize_limit(limit)
    limit.nil? ? MAX_LIMIT : limit.to_i
  end
end
