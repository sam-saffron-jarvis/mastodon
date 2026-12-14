# frozen_string_literal: true

# == Schema Information
#
# Table name: instances
#
#  accounts_count :bigint(8)
#  domain         :string           primary key
#

# Replacement for the retired Instance ActiveRecord model (a read-only
# materialized view). Reads and refreshes use InstanceQueries; domain-related
# rows are resolved through the retired models' explicit lookups.
class Instance
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new

  attribute :domain, S
  attribute :accounts_count, I

  attr_accessor :failure_days
  attr_writer :domain_block, :unavailable_domain, :domain_allow

  class << self
    def table_name = 'instances'
    def primary_key = 'domain'
    def column_names = %w(domain accounts_count)

    def default_per_page
      @per_page || (defined?(Kaminari) ? Kaminari.config.default_per_page : 40)
    end

    def paginates_per(count)
      @per_page = count.to_i
    end

    def refresh
      populated = read { |db| InstanceQueries::Populated.call(db) }&.populated
      Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        if populated
          InstanceQueries::RefreshConcurrently.call(db)
        else
          InstanceQueries::Refresh.call(db)
        end
      end
    end

    def find_by(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      domain = attrs[:domain]
      domain = attrs[:id] if domain.nil? && attrs.key?(:id)
      return if domain.nil?

      row = read { |db| InstanceQueries::FindByDomain.call(db, domain: domain.to_s) }
      from_row(row) if row
    end

    def find(id)
      domain = id.respond_to?(:domain) ? id.domain : id
      record = find_by(domain: domain)
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Instance with 'id'=#{id.inspect}"
    end

    def find_or_initialize_by(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      find_by(attrs) || new(attrs.slice(:domain, :accounts_count))
    end

    def exists?(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      domain = attrs[:domain]
      domain = attrs[:id] if domain.nil? && attrs.key?(:id)
      return false if domain.nil?

      read { |db| !InstanceQueries::ExistsByDomain.call(db, domain: domain.to_s).nil? }
    end

    def count
      read { |db| InstanceQueries::Count.call(db) }
    end

    def pluck(*columns)
      all.pluck(*columns)
    end

    def all
      Collection.new
    end

    def where(attributes = {})
      Collection.new.tap { |c| c.apply_where(attributes) }
    end

    def searchable
      Collection.new.tap(&:searchable!)
    end

    def matches_domain(value)
      Collection.new.tap { |c| c.matches_domain!(value) }
    end

    def domain_starts_with(value)
      Collection.new.tap { |c| c.domain_starts_with!(value) }
    end

    def by_domain_and_subdomains(domain)
      Collection.new.tap { |c| c.by_domain_and_subdomains!(domain) }
    end

    def with_domain_follows(domains)
      Collection.new.tap { |c| c.with_domain_follows!(domains) }
    end

    def from_row(row)
      instantiate(domain: row.domain, accounts_count: row.accounts_count)
    end
  end

  # Explicit immutable chain for the stock Instance scopes. It only exposes
  # the finite query shapes callers need; each terminal method runs a named
  # statement in InstanceQueries.
  class Collection
    include Enumerable

    def initialize(filters = {})
      @filters = filters
    end

    def searchable!
      @filters = @filters.merge(searchable: true)
      self
    end

    def apply_where(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.key?(:domain)
        @filters = @filters.merge(domains: Array(attrs[:domain]).map(&:to_s))
      elsif attrs.key?(:id)
        @filters = @filters.merge(domains: Array(attrs[:id]).map(&:to_s))
      else
        raise ArgumentError, "Unsupported Instance condition: #{attributes.inspect}"
      end
      self
    end

    def where(attributes = {})
      apply_where(attributes)
    end

    def matches_domain!(value)
      @filters = @filters.merge(matches_pattern: "%#{value}%")
      self
    end

    def matches_domain(value)
      matches_domain!(value)
    end

    def domain_starts_with!(value)
      @filters = @filters.merge(starts_pattern: "#{value.to_s.gsub(/[\\%_]/) { |char| "\\#{char}" }}%")
      self
    end

    def domain_starts_with(value)
      domain_starts_with!(value)
    end

    def by_domain_and_subdomains!(domain)
      @filters = @filters.merge(subdomain_pattern: "%.#{domain}")
      self
    end

    def by_domain_and_subdomains(domain)
      by_domain_and_subdomains!(domain)
    end

    def with_domain_follows!(domains)
      @filters = @filters.merge(with_domain_follows: Array(domains).map(&:to_s))
      self
    end

    def with_domain_follows(domains)
      with_domain_follows!(domains)
    end

    def limit(count)
      @limit = count
      self
    end

    def pluck(*columns)
      columns = columns.map(&:to_sym)
      values = to_a.map { |record| columns.map { |column| record.public_send(column) } }
      columns.size == 1 ? values.map(&:first) : values
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      @to_a ||= load_rows.map { |row| Instance.from_row(row) }.then { |records| @limit ? records.first(@limit) : records }
    end
    alias to_ary to_a

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def find_in_batches(batch_size: 1000)
      return enum_for(:find_in_batches, batch_size: batch_size) unless block_given?

      if searchable_only?
        after = nil
        loop do
          parts = [:searchable]
          binds = { limit: batch_size }
          unless after.nil?
            parts << :after_domain
            binds[:after_domain] = after
          end
          rows = Instance.read { |db| InstanceQueries::Batch.variant(*parts).call(db, **binds) }
          break if rows.empty?

          yield rows.map { |row| Instance.from_row(row) }
          break if rows.size < batch_size

          after = rows.last.domain
        end
      else
        to_a.each_slice(batch_size) { |batch| yield batch }
      end
    end

    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def exists? = !to_a.empty?
    def size = to_a.size
    alias length size
    def count = to_a.size
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def map(&block) = to_a.map(&block)
    def [](index) = to_a[index]

    def ==(other)
      to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    end
    alias eql? ==

    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def searchable_only?
      @filters.keys == [:searchable] && @limit.nil?
    end

    def load_rows
      parts = []
      binds = {}
      if @filters[:searchable]
        parts << :searchable
      end
      if @filters.key?(:matches_pattern)
        parts << :matches_domain
        binds[:matches_pattern] = @filters[:matches_pattern]
      end
      if @filters.key?(:starts_pattern)
        parts << :domain_starts_with
        binds[:starts_pattern] = @filters[:starts_pattern]
      end
      if @filters.key?(:subdomain_pattern)
        parts << :subdomains
        binds[:subdomain_pattern] = @filters[:subdomain_pattern]
      end
      if @filters.key?(:domains)
        parts << :domains_in
        binds[:domains] = @filters[:domains]
      end
      if @filters.key?(:with_domain_follows)
        parts << :with_domain_follows
        binds[:domains] = @filters[:with_domain_follows]
      end
      Instance.read { |db| InstanceQueries::Rows.variant(*parts).call(db, **binds) }
    end
  end

  def id
    domain
  end

  def readonly?
    true
  end

  def domain_block
    return @domain_block if defined?(@domain_block)

    @domain_block = DomainBlock.find_by(domain: domain)
  end

  def unavailable_domain
    return @unavailable_domain if defined?(@unavailable_domain)

    @unavailable_domain = UnavailableDomain.find_by(domain: domain)
  end

  def moderation_notes
    InstanceModerationNote.for_domain(domain)
  end

  def domain_allow
    return @domain_allow if defined?(@domain_allow)

    @domain_allow = NativeDomainAllow.find_by(domain: domain)
  end

  def delivery_failure_tracker
    @delivery_failure_tracker ||= DeliveryFailureTracker.new(domain)
  end

  def purgeable?
    unavailable? || domain_block&.suspend?
  end

  def unavailable?
    unavailable_domain.present?
  end

  def failing?
    failure_days.present? || unavailable?
  end

  def to_param
    domain
  end

  alias to_log_human_identifier to_param

  delegate :exhausted_deliveries_days, to: :delivery_failure_tracker

  def availability_over_days(num_days, end_date = Time.now.utc.to_date)
    failures_map    = exhausted_deliveries_days.index_with { true }
    period_end_at   = exhausted_deliveries_days.last || end_date
    period_start_at = period_end_at - num_days.days

    (period_start_at..period_end_at).map do |date|
      [date, failures_map[date]]
    end
  end
end
