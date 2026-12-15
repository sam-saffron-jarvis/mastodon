# frozen_string_literal: true

# == Schema Information
#
# Table name: account_deletion_requests
#
#  id         :bigint(8)        not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#
class AccountDeletionRequest
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  DELAY_TO_DELETION = 30.days.freeze

  INSERT_LABEL = 'AccountDeletionRequestQueries::Insert'.freeze
  DELETE_LABEL = 'AccountDeletionRequestQueries::Delete'.freeze
  DELETE_BY_ACCOUNT_LABEL = 'AccountDeletionRequestQueries::DeleteByAccountId'.freeze
  DELETE_ALL_LABEL = 'AccountDeletionRequestQueries::DeleteAll'.freeze

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :account_id, presence: true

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

    def reorder(ordering = nil)
      order(ordering)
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

    def take(count = 1)
      records = limit(count).to_a
      count == 1 ? records.first : records
    end

    def exists?(conditions = nil)
      scope = conditions.is_a?(Hash) ? where(conditions) : self
      !scope.to_a.empty?
    end

    def find(id)
      record = AccountDeletionRequest.find(id)
      if @conditions.empty? || matches?(record)
        record
      else
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDeletionRequest with 'id'=#{id.inspect}"
      end
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDeletionRequest")
    end

    def to_a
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
      parts << @order_part if @order_part
      if @limit_value
        parts << :limit
        binds[:limit] = @limit_value
      end
      rows = AccountDeletionRequest.read { |db| AccountDeletionRequestQueries::Collection.variant(*parts).call(db, **binds) }
      rows.map { |row| AccountDeletionRequest.from_row(row) }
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
    def delete_all
      to_a.each(&:destroy)
    end

    def destroy_all
      to_a.each(&:destroy)
    end

    private

    def dup_collection
      Collection.new(@conditions, order_part: @order_part, limit_value: @limit_value)
    end

    def apply_conditions(conds)
      conds.each do |key, value|
        case key
        when :id then @conditions[:id] = value.to_i
        when :ids then @conditions[:ids] = Array(value).map(&:to_i)
        when :account_id then @conditions[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :account then @conditions[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :account_ids then @conditions[:account_ids] = Array(value).map { |v| v.respond_to?(:id) ? v.id : v.to_i }
        else raise ArgumentError, "unsupported AccountDeletionRequest condition #{key.inspect}"
        end
      end
    end

    def matches?(record)
      @conditions.all? do |key, value|
        case key
        when :id then record.id == value.to_i
        when :ids then Array(value).map(&:to_i).include?(record.id)
        when :account_id then record.account_id == value.to_i
        when :account_ids then Array(value).map(&:to_i).include?(record.account_id)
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

    def all
      Collection.new
    end
    alias unscoped all

    def where(conditions = nil, **kwargs)
      Collection.new.where(conditions || {}, **kwargs)
    end

    def reorder(ordering = nil)
      Collection.new.order(ordering)
    end

    def order(ordering = nil)
      Collection.new.order(ordering)
    end

    def find(id)
      row = read { |db| AccountDeletionRequestQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDeletionRequest with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:account_id]
        row = read { |db| AccountDeletionRequestQueries::FindByAccountId.call(db, account_id: attrs[:account_id].to_i) }
        return row ? from_row(row) : nil
      end
      where(attrs).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDeletionRequest")
    end

    def exists?(attributes = {})
      where(attributes).exists?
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

    def oldest_first(limit:)
      rows = read { |db| AccountDeletionRequestQueries::Collection.variant(:order_id_asc, :limit).call(db, limit:) }
      rows.map { |row| from_row(row) }
    end

    def count
      read { |db| AccountDeletionRequestQueries::Count.call(db) }
    end

    def destroy_all
      all.each(&:destroy)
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

  def due_at
    created_at + DELAY_TO_DELETION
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
      AccountDeletionRequestQueries::Insert.call(
        db, account_id:, created_at: created_at || now, updated_at: now
      )
    end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @new_record = false
    self
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| AccountDeletionRequestQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'AccountDeletionRequest was not destroyed')
  end

  def reload(*)
    row = self.class.read { |db| AccountDeletionRequestQueries::Find.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDeletionRequest with 'id'=#{id.inspect}" unless row

    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    @destroyed = false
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

  def mark_persisted!
    @new_record = false
  end
end
