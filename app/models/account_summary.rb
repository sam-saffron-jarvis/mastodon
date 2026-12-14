# frozen_string_literal: true

# == Schema Information
#
# Table name: account_summaries
#
#  language   :string
#  sensitive  :boolean          default(FALSE), not null
#  account_id :bigint(8)        not null, primary key
#

class AccountSummary
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  # Accounts who haven't posted in this long won't be updated
  MAX_STATUS_AGE = 1.week

  UPSERT_LABEL = 'AccountSummaryQueries::Upsert'.freeze
  DELETE_LABEL = 'AccountSummaryQueries::Delete'.freeze
  REFRESH_DELETE_LABEL = 'AccountSummaryQueries::RefreshDelete'.freeze
  REFRESH_UPSERT_LABEL = 'AccountSummaryQueries::RefreshUpsert'.freeze

  attribute :account_id, :integer, limit: 8
  attribute :language, :string
  attribute :sensitive, :boolean, default: false

  class Collection
    include Enumerable

    def initialize(conditions = {}, order_part: nil, locale: nil, merge_ids: nil)
      @conditions = conditions.dup
      @order_part = order_part
      @locale = locale
      @merge_ids = merge_ids
    end

    def where(conditions = nil, **kwargs)
      conds = (conditions || {}).to_h.symbolize_keys.merge(kwargs)
      dup_collection.tap { |c| c.send(:apply_conditions, conds) }
    end

    def safe
      where(sensitive: false)
    end

    def localized(locale)
      dup_collection.tap do |c|
        c.instance_variable_set(:@locale, locale.to_s)
        c.instance_variable_set(:@order_part, :order_localized)
      end
    end

    def filtered
      dup_collection.tap { |c| c.conditions[:filtered] = true }
    end

    def in_order_of(column, values, filter: true)
      if column.to_sym == :language && values.is_a?(Array) && values.size == 1
        localized(values.first)
      else
        self
      end
    end

    def merge(other)
      other_ids = if other.respond_to?(:pluck)
                    other.pluck(:account_id)
                  else
                    Array(other).map { |r| r.respond_to?(:account_id) ? r.account_id : r.to_i }
                  end
      dup_collection.tap do |c|
        c.instance_variable_set(:@merge_ids, c.merge_ids ? (c.merge_ids & other_ids) : other_ids)
        if other.instance_variable_get(:@order_part) == :order_localized
          c.instance_variable_set(:@order_part, :order_localized)
          c.instance_variable_set(:@locale, other.instance_variable_get(:@locale))
        end
      end
    end

    def order(ordering = nil)
      return self if ordering.nil?

      key, dir = ordering.is_a?(Hash) ? ordering.first : [ordering, :asc]
      part = key.to_sym == :account_id && dir.to_s.downcase == 'desc' ? :order_account_id_desc : :order_account_id_asc
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, part) }
    end

    def limit(value)
      dup_collection.tap { |c| c.set_limit(value.to_i) }
    end

    def offset(value)
      dup_collection.tap { |c| c.set_offset(value.to_i) }
    end

    def includes(*) = self
    def preload(*) = self

    def find(account_id)
      record = AccountSummary.find(account_id)
      if @conditions.empty? || matches?(record)
        record
      else
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountSummary with 'account_id'=#{account_id.inspect}"
      end
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountSummary")
    end

    def exists?(conditions = nil)
      conditions.is_a?(Hash) ? where(conditions).exists? : !to_a.empty?
    end

    def to_a
      parts, binds = filter_parts_and_binds
      parts << @order_part if @order_part
      if @limit_value
        parts << :limit
        binds[:limit] = @limit_value
      end
      if @offset_value
        parts << :offset
        binds[:offset] = @offset_value
      end
      rows = AccountSummary.read { |db| AccountSummaryQueries::Collection.variant(*parts).call(db, **binds) }
      rows.map { |row| AccountSummary.from_row(row) }
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def any?(*args, &block) = to_a.any?(*args, &block)
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def pluck(*cols) = to_a.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def select(*cols) = cols.size == 1 ? pluck(cols.first) : to_a
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    def inspect = to_a.inspect

    def merge_ids
      @merge_ids
    end

    attr_reader :conditions

    def set_limit(value)
      @limit_value = value
    end

    def set_offset(value)
      @offset_value = value
    end

    private

    def dup_collection
      copy = Collection.new(@conditions, order_part: @order_part, locale: @locale, merge_ids: @merge_ids)
      copy.set_limit(@limit_value) if @limit_value
      copy.set_offset(@offset_value) if @offset_value
      copy
    end

    def apply_conditions(conds)
      conds.each do |key, value|
        case key
        when :account_id
          value = value.respond_to?(:id) ? value.id : value
          if value.is_a?(Array)
            @conditions[:account_ids] = value.map(&:to_i)
          else
            @conditions[:account_id] = value.to_i
          end
        when :account
          @conditions[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :account_ids
          @conditions[:account_ids] = Array(value).map(&:to_i)
        when :id
          @conditions[:account_id] = value.to_i
        when :ids
          @conditions[:account_ids] = Array(value).map(&:to_i)
        when :sensitive
          cast = ActiveModel::Type::Boolean.new.cast(value)
          @conditions[cast ? :sensitive_true : :sensitive_false] = true
        else
          raise ArgumentError, "unsupported AccountSummary condition #{key.inspect}"
        end
      end
    end

    def filter_parts_and_binds
      parts = []
      binds = {}
      conds = @conditions
      if conds.key?(:account_id)
        parts << :account_id
        binds[:account_id] = conds[:account_id].to_i
      end
      if conds.key?(:account_ids)
        parts << :account_ids
        binds[:account_ids] = Array(conds[:account_ids]).map(&:to_i)
      end
      parts << :sensitive_false if conds[:sensitive_false]
      parts << :sensitive_true if conds[:sensitive_true]
      parts << :filtered if conds[:filtered]
      if @merge_ids
        parts << :merge_ids
        binds[:merge_ids] = @merge_ids
      end
      if @order_part == :order_localized
        binds[:locale] = @locale.to_s
      end
      [parts, binds]
    end

    def matches?(record)
      @conditions.all? do |key, value|
        case key
        when :account_id then record.account_id == value.to_i
        when :account_ids then Array(value).map(&:to_i).include?(record.account_id)
        when :sensitive_false then record.sensitive == false
        when :sensitive_true then record.sensitive == true
        else true
        end
      end
    end
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      attrs = attributes.to_h.transform_keys(&:to_s)
      record = new(attrs.slice(*attribute_names))
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      instantiate(row.to_h)
    end

    def read
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
    end

    def write(label)
      if Mastodon::QsqlRuntime.ar_free?
        Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: [label]) { |db| yield db }
      else
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
      end
    end

    def readonly?
      true
    end

    def all = Collection.new
    alias unscoped all

    def where(conditions = nil, **kwargs)
      Collection.new.where(conditions || {}, **kwargs)
    end

    def safe
      Collection.new.safe
    end

    def localized(locale)
      Collection.new.localized(locale)
    end

    def filtered
      Collection.new.filtered
    end

    def in_order_of(column, values, filter: true)
      Collection.new.in_order_of(column, values, filter:)
    end

    def find(account_id)
      row = read { |db| AccountSummaryQueries::Find.call(db, account_id: account_id.to_i) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountSummary with 'account_id'=#{account_id.inspect}")
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountSummary")
    end

    def exists?(attributes = {})
      where(attributes).exists?
    end

    def count
      read { |db| AccountSummaryQueries::Count.call(db) }
    end

    def create(attributes = {})
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = {})
      record = new(attributes)
      record.save!
      record
    end

    def insert_all!(rows)
      Array(rows).each do |row|
        attrs = row.to_h.symbolize_keys
        attrs[:sensitive] = false if attrs[:sensitive].nil?
        write(UPSERT_LABEL) do |db|
          AccountSummaryQueries::Upsert.call(
            db, account_id: attrs[:account_id].to_i, language: attrs[:language], sensitive: attrs[:sensitive] == true
          )
        end
      end
      []
    end

    def refresh
      write(REFRESH_DELETE_LABEL) { |db| AccountSummaryQueries::RefreshDelete.call(db) }

      recent_only = count.positive?
      after_id = 0
      since = MAX_STATUS_AGE.ago

      loop do
        rows = read do |db|
          if recent_only
            AccountSummaryQueries::RefreshIds.variant(:after_id, :recent_only).call(
              db, after_id:, since:, limit: 1000
            )
          else
            AccountSummaryQueries::RefreshIds.variant(:after_id).call(db, after_id:, limit: 1000)
          end
        end
        break if rows.empty?

        ids = rows.map(&:id).map(&:to_i)
        write(REFRESH_UPSERT_LABEL) { |db| AccountSummaryQueries::RefreshUpsert.call(db, ids:) }
        after_id = ids.last
        break if ids.size < 1000
      end
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def save
    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    row = self.class.write(UPSERT_LABEL) do |db|
      AccountSummaryQueries::Upsert.call(db, account_id: account_id.to_i, language:, sensitive: sensitive == true)
    end
    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    self
  end

  def reload(*)
    row = self.class.read { |db| AccountSummaryQueries::Find.call(db, account_id: account_id.to_i) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountSummary with 'account_id'=#{account_id.inspect}" unless row

    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    self
  end

  def destroy
    self.class.write(DELETE_LABEL) { |db| AccountSummaryQueries::Delete.call(db, account_id: account_id.to_i) }
    @destroyed = true
    self
  end

  def destroy!
    destroy
  end

  def ==(other)
    other.instance_of?(self.class) && !account_id.nil? && other.account_id == account_id
  end
  alias eql? ==

  def hash
    [self.class, account_id].hash
  end

  private

  def mark_persisted!
    @new_record = false
  end
end
