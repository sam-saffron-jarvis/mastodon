# frozen_string_literal: true

# == Schema Information
#
# Table name: account_pins
#
#  id                :bigint(8)        not null, primary key
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint(8)        not null
#  target_account_id :bigint(8)        not null
#
class AccountPin
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  INSERT_LABEL = 'AccountPinQueries::Insert'.freeze
  DELETE_LABEL = 'AccountPinQueries::Delete'.freeze
  DELETE_BY_IDS_LABEL = 'AccountPinQueries::DeleteByIds'.freeze
  DELETE_BY_ACCOUNT_LABEL = 'AccountPinQueries::DeleteByAccountId'.freeze

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :target_account_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :account_id, :target_account_id, presence: true
  validate :validate_follow_relationship

  class Collection
    include Enumerable

    def initialize(conditions = {}, order_part: nil, limit_value: nil)
      @conditions = conditions.dup
      @order_part = order_part
      @limit_value = limit_value
    end

    def where(conditions = nil, **kwargs)
      conds = (conditions || {}).to_h.symbolize_keys.merge(kwargs)
      dup_collection.tap { |c| c.send(:apply_conditions, conds) }
    end

    def order(ordering = nil)
      return self if ordering.nil?

      key, dir = ordering.is_a?(Hash) ? ordering.first : [ordering, :asc]
      part = key.to_sym == :id && dir.to_s.downcase == 'desc' ? :order_id_desc : :order_id_asc
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, part) }
    end

    def limit(value)
      dup_collection.tap { |c| c.instance_variable_set(:@limit_value, value.to_i) }
    end

    def includes(*) = self
    def preload(*) = self
    def references(*) = self

    def build(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      attrs[:account_id] ||= @conditions[:account_id] if @conditions[:account_id]
      attrs[:target_account_id] ||= @conditions[:target_account_id] if @conditions[:target_account_id]
      AccountPin.new(attrs)
    end
    alias new build

    def create(attributes = {})
      record = build(attributes)
      record.save
      record
    end

    def create!(attributes = {})
      record = build(attributes)
      record.save!
      record
    end

    def find_or_initialize_by(attributes = {})
      find_by(attributes) || build(attributes)
    end

    def find_or_create_by!(attributes = {})
      find_by(attributes) || create!(attributes)
    end

    def find_by(attributes = {})
      where(attributes).first
    end

    def find_by!(attributes = {})
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountPin")
    end

    def find(id)
      record = AccountPin.find(id)
      if @conditions.empty? || matches?(record)
        record
      else
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountPin with 'id'=#{id.inspect}"
      end
    end

    def exists?(conditions = nil)
      if conditions.is_a?(Hash)
        where(conditions).exists?
      elsif conditions.nil?
        !to_a.empty?
      else
        AccountPin.exists?(id: conditions)
      end
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size.to_i) { |batch| yield batch }
    end

    def delete_all
      ids = to_a.map(&:id)
      return 0 if ids.empty?

      AccountPin.write(DELETE_BY_IDS_LABEL) { |db| AccountPinQueries::DeleteByIds.call(db, ids:) }
      ids.size
    end
    alias destroy_all delete_all

    def to_a
      parts, binds = filter_parts_and_binds
      parts << @order_part if @order_part
      if @limit_value
        parts << :limit
        binds[:limit] = @limit_value
      end
      rows = AccountPin.read { |db| AccountPinQueries::Collection.variant(*parts).call(db, **binds) }
      rows.map { |row| AccountPin.from_row(row) }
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

    private

    def dup_collection
      Collection.new(@conditions, order_part: @order_part, limit_value: @limit_value)
    end

    def apply_conditions(conds)
      conds.each do |key, value|
        case key
        when :id then @conditions[:id] = value.to_i
        when :ids then @conditions[:ids] = Array(value).map(&:to_i)
        when :account_id
          if value.is_a?(Array)
            @conditions.delete(:account_id)
            @conditions[:account_ids] = value.map { |v| v.respond_to?(:id) ? v.id : v.to_i }
          else
            @conditions[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
          end
        when :account then @conditions[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :target_account_id
          if value.is_a?(Array)
            @conditions.delete(:target_account_id)
            @conditions[:target_account_ids] = value.map { |v| v.respond_to?(:id) ? v.id : v.to_i }
          else
            @conditions[:target_account_id] = value.respond_to?(:id) ? value.id : value.to_i
          end
        when :target_account then @conditions[:target_account_id] = value.respond_to?(:id) ? value.id : value.to_i
        else raise ArgumentError, "unsupported AccountPin condition #{key.inspect}"
        end
      end
    end

    def filter_parts_and_binds
      parts = []
      binds = {}
      conds = @conditions
      if conds.key?(:id)
        parts << :id
        binds[:id] = conds[:id].to_i
      end
      if conds.key?(:ids)
        parts << :ids
        binds[:ids] = Array(conds[:ids]).map(&:to_i)
      end
      if conds.key?(:account_id)
        parts << :account_id
        binds[:account_id] = conds[:account_id].to_i
      end
      if conds.key?(:account_ids)
        parts << :account_ids
        binds[:account_ids] = Array(conds[:account_ids]).map(&:to_i)
      end
      if conds.key?(:target_account_id)
        parts << :target_account_id
        binds[:target_account_id] = conds[:target_account_id].to_i
      end
      if conds.key?(:target_account_ids)
        parts << :target_account_ids
        binds[:target_account_ids] = Array(conds[:target_account_ids]).map(&:to_i)
      end
      [parts, binds]
    end

    def matches?(record)
      @conditions.all? do |key, value|
        case key
        when :id then record.id == value.to_i
        when :ids then Array(value).map(&:to_i).include?(record.id)
        when :account_id then record.account_id == value.to_i
        when :account_ids then Array(value).map(&:to_i).include?(record.account_id)
        when :target_account_id then record.target_account_id == value.to_i
        when :target_account_ids then Array(value).map(&:to_i).include?(record.target_account_id)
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

    def all = Collection.new
    alias unscoped all

    def where(conditions = nil, **kwargs)
      Collection.new.where(conditions || {}, **kwargs)
    end

    def find(id)
      row = read { |db| AccountPinQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountPin with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountPin")
    end

    def find_or_initialize_by(attributes)
      find_by(attributes) || new(attributes)
    end

    def find_or_create_by!(attributes)
      find_by(attributes) || create!(attributes)
    end

    def exists?(attributes = {})
      if attributes.is_a?(Hash)
        where(attributes).exists?
      else
        where(id: attributes).exists?
      end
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

    def count
      read { |db| AccountPinQueries::Count.call(db) }
    end

    def delete_all
      all.delete_all
    end
    alias destroy_all delete_all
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

  def target_account
    return @target_account if defined?(@target_account)

    @target_account = target_account_id && Account.find_by(id: target_account_id)
  end

  def target_account=(value)
    @target_account = value
    self.target_account_id = value&.id
  end

  def save
    return false unless valid?

    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.now.utc
    row = self.class.write(INSERT_LABEL) do |db|
      AccountPinQueries::Insert.call(db, account_id:, target_account_id:, created_at: now, updated_at: now)
    end
    assign_row(row)
    invalidate_caches!
    self
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| AccountPinQueries::Delete.call(db, id:) }
    @destroyed = true
    invalidate_caches!
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'AccountPin was not destroyed')
  end

  def reload(*)
    row = self.class.read { |db| AccountPinQueries::Find.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountPin with 'id'=#{id.inspect}" unless row

    assign_row(row)
    self
  end

  def to_param
    id&.to_s
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def validate_follow_relationship
    return if account.nil? || target_account.nil?

    errors.add(:base, I18n.t('accounts.pin_errors.following')) unless account.following?(target_account)
  rescue ArgumentError
    errors.add(:base, I18n.t('accounts.pin_errors.following'))
  end

  def mark_persisted!
    @new_record = false
  end

  def assign_row(row)
    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    @destroyed = false
  end

  def invalidate_caches!
    Rails.cache.delete(['relationships', account_id, target_account_id])
    Rails.cache.delete(['relationships', target_account_id, account_id])
  end
end
