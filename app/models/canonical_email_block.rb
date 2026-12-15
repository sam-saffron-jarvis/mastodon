# frozen_string_literal: true

# == Schema Information
#
# Table name: canonical_email_blocks
#
#  id                   :bigint(8)        not null, primary key
#  canonical_email_hash :string           default(""), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  reference_account_id :bigint(8)
#
# Plain ActiveModel replacement for the retired CanonicalEmailBlock
# ActiveRecord model. All SQL is in CanonicalEmailBlockQueries.
class CanonicalEmailBlock
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Serialization
  extend ActiveModel::Naming

  INSERT_LABEL = 'CanonicalEmailBlockQueries::Insert'.freeze
  REASSIGN_REFERENCE_LABEL = 'CanonicalEmailBlockQueries::ReassignReferenceAccountId'.freeze
  DELETE_LABEL = 'CanonicalEmailBlockQueries::Delete'.freeze
  DELETE_BY_REFERENCE_LABEL = 'CanonicalEmailBlockQueries::DeleteByReferenceAccountId'.freeze
  DELETE_BY_HASH_LABEL = 'CanonicalEmailBlockQueries::DeleteByHash'.freeze

  attribute :id, :integer, limit: 8
  attribute :canonical_email_hash, :string
  attribute :reference_account_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :canonical_email_hash, presence: true
  validate :validate_hash_uniqueness

  class Collection
    include Enumerable

    def initialize(conditions: {}, order_dir: :asc)
      @conditions = conditions
      @order_dir = order_dir
    end

    def where(conditions = {})
      attrs = conditions.to_h.symbolize_keys
      attrs[:reference_account_id] = attrs.delete(:reference_account).id if attrs.key?(:reference_account)
      unknown = attrs.keys - %i[id canonical_email_hash reference_account_id reference_account_ids]
      raise ArgumentError, "unsupported CanonicalEmailBlock conditions #{unknown.inspect}" unless unknown.empty?

      Collection.new(conditions: @conditions.merge(attrs), order_dir: @order_dir)
    end

    def order(ordering = {})
      desc = ordering.is_a?(Hash) ? ordering.values.first.to_s == 'desc' : ordering.to_s == 'desc'
      Collection.new(conditions: @conditions, order_dir: desc ? :desc : :asc)
    end

    def includes(*) = self
    def reorder(*) = self
    def preload(*) = self

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end
    alias each_ordered find_each

    def to_a_paginated_by_id(limit, options = {})
      records = to_a
      if options[:min_id].present?
        records = records.select { |r| r.id > options[:min_id].to_i }
        records = records.select { |r| r.id < options[:max_id].to_i } if options[:max_id].present?
        records = records.sort_by(&:id).first(limit).reverse
      else
        records = sort_by_id(records).reverse
        records = records.select { |r| r.id < options[:max_id].to_i } if options[:max_id].present?
        records = records.select { |r| r.id > options[:since_id].to_i } if options[:since_id].present?
        records = records.first(limit)
      end
      records
    end

    def find(id)
      rows = CanonicalEmailBlock.read { |db| CanonicalEmailBlockQueries::Find.call(db, id:) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find CanonicalEmailBlock with 'id'=#{id.inspect}" unless rows

      record = CanonicalEmailBlock.from_row(rows)
      record
    end

    def destroy_all
      matched = to_a
      matched.each(&:destroy)
      matched.size
    end

    def delete_all
      if @conditions.key?(:reference_account_id) && !@conditions[:reference_account_id].is_a?(Array)
        CanonicalEmailBlock.write(CanonicalEmailBlock::DELETE_BY_REFERENCE_LABEL) do |db|
          CanonicalEmailBlockQueries::DeleteByReferenceAccountId.call(db, reference_account_id: @conditions[:reference_account_id])
        end
      elsif @conditions.key?(:canonical_email_hash) && !@conditions[:canonical_email_hash].is_a?(Array)
        CanonicalEmailBlock.write(CanonicalEmailBlock::DELETE_BY_HASH_LABEL) do |db|
          CanonicalEmailBlockQueries::DeleteByHash.call(db, canonical_email_hash: @conditions[:canonical_email_hash])
        end
      else
        to_a.each(&:destroy)
      end
    end

    def count(*args, &block)
      args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    end
    alias async_count count

    def page(number = 1, per: Kaminari.config.default_per_page)
      Kaminari.paginate_array(to_a, total_count: to_a.size).page(number).per(per)
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def to_a
      rows = CanonicalEmailBlock.read do |db|
        if @conditions.key?(:canonical_email_hash) && !@conditions[:canonical_email_hash].is_a?(Array)
          CanonicalEmailBlockQueries::ByHash.call(db, canonical_email_hash: @conditions[:canonical_email_hash])
        elsif @conditions.key?(:reference_account_id) && !@conditions[:reference_account_id].is_a?(Array)
          CanonicalEmailBlockQueries::ByReferenceAccountId.call(db, reference_account_id: @conditions[:reference_account_id])
        elsif @conditions.key?(:reference_account_ids)
          CanonicalEmailBlockQueries::ByReferenceAccountIds.call(db, reference_account_ids: Array(@conditions[:reference_account_ids]).map(&:to_i))
        elsif @conditions.key?(:id)
          CanonicalEmailBlockQueries::ByIds.call(db, ids: Array(@conditions[:id]).map(&:to_i))
        else
          CanonicalEmailBlockQueries::All.call(db)
        end
      end
      records = rows.map { |row| CanonicalEmailBlock.from_row(row) }
      if @conditions.key?(:id) && !@conditions[:id].is_a?(Array)
        records.select! { |r| r.id == @conditions[:id].to_i }
      end
      records.reverse! if @order_dir == :desc
      records
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def any?(*a, &b) = to_a.any?(*a, &b)
    def size = to_a.size
    alias length size
    def first = to_a.first
    def last = to_a.last
    def exists? = !to_a.empty?
    def ids = to_a.map(&:id)

    private

    def sort_by_id(records)
      records.sort_by(&:id)
    end
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      record = new(attributes)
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

    def normalize_value_for(name, value)
      raise ArgumentError, "unsupported canonical field: #{name}" unless name.to_sym == :email

      canonicalize_email(value) unless value.nil?
    end

    def canonicalize_email(email)
      email
        .downcase
        .split('@', 2)
        .then { |local, domain| [canonical_username(local), domain] }
        .join('@')
    end

    def canonical_username(username)
      username
        .to_s
        .delete('.')
        .split('+', 2)
        .first
    end

    def digest(value)
      Digest::SHA256.hexdigest(value)
    end

    def all
      Collection.new
    end
    alias unscoped all

    def where(conditions = {})
      Collection.new.where(conditions)
    end

    def order(ordering = {})
      Collection.new.order(ordering)
    end

    def matching_email(email)
      Collection.new(conditions: { canonical_email_hash: digest(canonicalize_email(email)) })
    end

    def block?(email)
      read { |db| !CanonicalEmailBlockQueries::ExistsByHash.call(db, canonical_email_hash: digest(canonicalize_email(email))).nil? }
    end

    def exists?(conditions = {})
      attrs = conditions.to_h.symbolize_keys
      if attrs.keys == [:reference_account_id]
        return read { |db| !CanonicalEmailBlockQueries::ExistsByReferenceAccountId.call(db, reference_account_id: attrs[:reference_account_id]).nil? }
      end

      where(conditions).exists?
    end

    def find(id)
      row = read { |db| CanonicalEmailBlockQueries::Find.call(db, id: id) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find CanonicalEmailBlock with 'id'=#{id.inspect}")
    end

    def find_by(conditions = {})
      where(conditions).first
    end

    def find_by!(conditions = {})
      find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find CanonicalEmailBlock")
    end

    def count
      read { |db| CanonicalEmailBlockQueries::Count.call(db) }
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
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
    @destroyed = false
    @reference_account = nil
    self
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  attr_reader :email

  def email=(value)
    @email = self.class.normalize_value_for(:email, value)
    self.canonical_email_hash = self.class.digest(@email) if @email
  end

  def reference_account
    return nil if reference_account_id.nil?

    @reference_account ||= Account.find_by(id: reference_account_id)
  end

  def reference_account=(account)
    self.reference_account_id = account&.id
  end

  def save
    return false unless valid?

    save!
    true
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.now.utc
    row = self.class.write(INSERT_LABEL) do |db|
      CanonicalEmailBlockQueries::Insert.call(
        db, canonical_email_hash:, reference_account_id:, created_at: now, updated_at: now
      )
    end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @new_record = false
    self
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    update(attributes) || raise(ActiveModel::ValidationError, self)
  end

  def update_attribute(attribute, value)
    raise ArgumentError, "unsupported CanonicalEmailBlock attribute #{attribute.inspect}" unless attribute.to_sym == :reference_account_id

    now = Time.now.utc
    self.class.write(REASSIGN_REFERENCE_LABEL) do |db|
      CanonicalEmailBlockQueries::ReassignReferenceAccountId.call(db, id:, value:, updated_at: now)
    end
    self.reference_account_id = value
    self.updated_at = now
    true
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| CanonicalEmailBlockQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'CanonicalEmailBlock was not destroyed')
  end

  def to_log_human_identifier
    canonical_email_hash
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def validate_hash_uniqueness
    return if canonical_email_hash.blank?

    exists = if new_record?
               self.class.read { |db| CanonicalEmailBlockQueries::ExistsByHash.call(db, canonical_email_hash:) }
             else
               self.class.read { |db| CanonicalEmailBlockQueries::ExistsByHashExcept.call(db, canonical_email_hash:, id:) }
             end
    errors.add(:canonical_email_hash, :taken) if exists
  end
end
