# frozen_string_literal: true

# == Schema Information
#
# Table name: global_follow_recommendations
#
#  rank       :decimal(, )      not null
#  reason     :string           not null, is an Array
#  stale      :boolean          default(FALSE), not null
#  account_id :bigint(8)        not null, primary key
#

class FollowRecommendation
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  B = ActiveModel::Type::Boolean.new
  S = StatusGraph::Record::ArrayType.new

  class RankType < ActiveModel::Type::Value
    def cast(value)
      return value if value.nil? || value.is_a?(Numeric) || value.is_a?(BigDecimal)

      Float(value)
    rescue ArgumentError, TypeError
      nil
    end
  end

  attribute :account_id, I
  attribute :rank, RankType.new
  attribute :reason, S, default: []
  attribute :stale, B, default: false

  class << self
    def table_name = 'global_follow_recommendations'
    def primary_key = 'account_id'
    def column_names = %w(account_id rank reason stale)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil
    def readonly? = true

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record
    end

    def from_row(row)
      instantiate(
        account_id: row.account_id, rank: row.rank,
        reason: row.reason, stale: row.stale
      )
    end

    def all
      Collection.new
    end
    alias unscoped all

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def unsupressed
      Collection.new.tap(&:unsupressed!)
    end

    def localized(locale)
      Collection.new.tap { |c| c.localized!(locale) }
    end

    def find(account_id)
      cast = cast_id(account_id)
      row = (read { |db| FollowRecommendationQueries::Find.call(db, account_id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find FollowRecommendation with 'id'=#{account_id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      if attrs.keys == [:account_id]
        cast = cast_id(attrs[:account_id])
        return nil unless cast

        row = read { |db| FollowRecommendationQueries::Find.call(db, account_id: cast) }
        return row && from_row(row)
      end
      where(attrs).first
    end

    def find_by!(attributes = nil, **keywords)
      find_by(attributes, **keywords) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find FollowRecommendation")
    end

    def count
      read { |db| FollowRecommendationQueries::Count.call(db) }
    end

    def exists?(attributes = nil)
      case attributes
      when Hash, Array
        where(attributes).exists?
      when NilClass
        !count.zero?
      else
        !find_by(account_id: attributes).nil?
      end
    end

    def insert_all(rows)
      Array(rows).each do |attrs|
        attrs = attrs.to_h.symbolize_keys
        write do |db|
          FollowRecommendationQueries::Upsert.call(
            db,
            account_id: attrs.fetch(:account_id).to_i,
            rank: attrs.fetch(:rank),
            reason: Array(attrs.fetch(:reason, [])).map(&:to_s),
            stale: !!attrs.fetch(:stale, false)
          )
        end
      end
      Array(rows)
    end

    def insert_all!(rows)
      insert_all(rows)
    end

    def create(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save!
      record
    end

    def refresh
      exists_table = read { |db| FollowRecommendationQueries::TableExists.call(db) }
      return unless exists_table

      write { |db| FollowRecommendationQueries::MarkStale.call(db) }
      write { |db| FollowRecommendationQueries::Refresh.call(db) }
      write { |db| FollowRecommendationQueries::DeleteStale.call(db) }
    end
  end

  class Collection
    include Enumerable

    def initialize(filters = {})
      @filters = filters
      @unsupressed = false
      @require_summary = false
      @locale = nil
      @order_rank_desc = false
      @limit = nil
      @offset = 0
      @loaded = nil
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :account_id
          value = value.respond_to?(:account_id) ? value.account_id : value
          @filters[:account_id] = value
        when :account_ids
          @filters[:account_ids] = Array(value).map(&:to_i)
        when :stale
          @filters[:stale] = ActiveModel::Type::Boolean.new.cast(value)
        when :reason
          raise NotImplementedError, 'reason filter is not supported'
        else
          raise ArgumentError, "Unsupported FollowRecommendation condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      apply_where((attributes || {}).merge(keywords))
    end

    def unsupressed!
      @unsupressed = true
      @loaded = nil
      self
    end

    def localized!(locale)
      @locale = locale.to_s
      @require_summary = true
      @unsupressed = true
      @loaded = nil
      self
    end

    def joins(name = nil)
      if name.to_sym == :account_summary
        @require_summary = true
        @loaded = nil
      end
      self
    end
    alias includes joins

    def merge(other)
      return self unless other.respond_to?(:to_a)

      ids = other.to_a.map do |record|
        if record.respond_to?(:account_id)
          record.account_id
        elsif record.respond_to?(:id)
          record.id
        else
          record
        end
      end.map(&:to_i)
      current = @filters[:account_ids]
      @filters[:account_ids] = current ? (current & ids) : ids
      @loaded = nil
      self
    end

    def order(ordering)
      copy = dup_collection
      if ordering.is_a?(Hash) && ordering.keys.map(&:to_sym) == [:rank]
        copy.instance_variable_set(:@order_rank_desc, ordering.values.first.to_s.downcase == 'desc')
      end
      copy.instance_variable_set(:@loaded, nil)
      copy
    end
    alias reorder order

    def limit(value)
      copy = dup_collection
      copy.instance_variable_set(:@limit, value.to_i)
      copy.instance_variable_set(:@loaded, nil)
      copy
    end

    def offset(value)
      copy = dup_collection
      copy.instance_variable_set(:@offset, value.to_i)
      copy.instance_variable_set(:@loaded, nil)
      copy
    end

    def load_rows(rows)
      @loaded = rows
      self
    end

    def to_a
      return @loaded if @loaded

      binds = query_binds
      binds[:limit] = @limit || 100_000
      binds[:offset] = @offset || 0
      rows = FollowRecommendation.read { |db| FollowRecommendationQueries::Rows.call(db, **binds) }
      @loaded = rows.map { |row| FollowRecommendation.from_row(row) }
    end
    alias to_ary to_a

    def each(&block) = block ? to_a.each(&block) : to_a.each
    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def none? = empty?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*args) = args.empty? ? to_a.first : to_a.first(*args)
    def last(*args) = args.empty? ? to_a.last : to_a.last(*args)
    def map(&block) = to_a.map(&block)
    def find_each(&block) = to_a.each(&block)
    def find_in_batches(batch_size: 1000)
      return enum_for(:find_in_batches, batch_size: batch_size) unless block_given?

      to_a.each_slice(batch_size) { |batch| yield batch }
    end
    def in_batches(of: 1000)
      return self unless block_given?

      to_a.each_slice(of) { |slice| yield self.class.new.tap { |c| c.load_rows(slice) } }
      self
    end
    def pluck(*columns)
      values = to_a.map { |record| columns.map { |column| record.public_send(column) } }
      columns.size == 1 ? values.map(&:first) : values
    end
    def exists? = !to_a.empty?
    def find_by(attributes = nil, **keywords) = where((attributes || {}).merge(keywords)).first
    def find(account_id)
      where(account_id: account_id).first || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find FollowRecommendation with 'id'=#{account_id.inspect}")
    end
    def delete_all
      binds = {
        account_id: @filters[:account_id]&.to_i,
        account_ids: @filters[:account_ids] || [],
        stale: @filters.key?(:stale) ? @filters[:stale] : nil,
      }
      FollowRecommendation.write { |db| FollowRecommendationQueries::DeleteWhere.call(db, **binds) }
      @loaded = []
      self
    end
    def destroy_all
      to_a.each(&:destroy)
      self
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def query_binds
      {
        account_id: @filters[:account_id]&.to_i,
        account_ids: @filters[:account_ids] || [],
        stale: @filters.key?(:stale) ? @filters[:stale] : nil,
        unsupressed: @unsupressed,
        require_summary: @require_summary,
        locale: @locale,
        order_rank_desc: @order_rank_desc,
      }
    end

    def dup_collection
      copy = self.class.new(@filters.dup)
      copy.instance_variable_set(:@unsupressed, @unsupressed)
      copy.instance_variable_set(:@require_summary, @require_summary)
      copy.instance_variable_set(:@locale, @locale)
      copy.instance_variable_set(:@order_rank_desc, @order_rank_desc)
      copy.instance_variable_set(:@limit, @limit)
      copy.instance_variable_set(:@offset, @offset)
      copy
    end
  end

  attr_writer :account, :account_summary

  def id = account_id

  def account
    return @account if defined?(@account) && @account
    return nil if account_id.nil?

    @account = Account.find_by(id: account_id)
  end

  def preload_account(record)
    @account = record
    self
  end

  def account_summary
    return @account_summary if defined?(@account_summary) && @account_summary
    return nil if account_id.nil?

    @account_summary = AccountSummary.find_by(account_id: account_id)
  end

  def preload_account_summary(record)
    @account_summary = record
    self
  end

  def save(validate: true)
    return false if validate && !valid?

    now = Time.current.floor(6)
    row = self.class.write do |db|
      FollowRecommendationQueries::Insert.call(
        db,
        account_id: account_id,
        rank: rank,
        reason: Array(reason).map(&:to_s),
        stale: stale? || false
      )
    end
    assign_row(row)
    mark_persisted
    self
  rescue PG::UniqueViolation
    raise Mastodon::Persistence::RecordNotUnique, "Duplicate follow recommendation for account #{account_id}"
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def stale? = !!stale

  def destroy
    return self unless persisted?

    self.class.write do |db|
      FollowRecommendationQueries::DeleteWhere.call(
        db, account_id: account_id.to_i, account_ids: [], stale: nil
      )
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| FollowRecommendationQueries::Find.call(db, account_id: account_id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find FollowRecommendation with 'id'=#{account_id.inspect}" unless row

    assign_row(row)
    mark_persisted
    self
  end

  private

  def assign_row(row)
    self.account_id = row.account_id
    self.rank = row.rank
    self.reason = row.reason
    self.stale = row.stale
  end
end
