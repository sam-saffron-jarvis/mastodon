# frozen_string_literal: true

# == Schema Information
#
# Table name: account_migrations
#
#  id                :bigint(8)        not null, primary key
#  acct              :string           default(""), not null
#  followers_count   :bigint(8)        default(0), not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint(8)
#  target_account_id :bigint(8)
#
class AccountMigration
  include ActiveModel::Model
  include ActiveModel::Attributes
  include Redisable
  include Lockable
  extend ActiveModel::Naming

  COOLDOWN_PERIOD = 30.days.freeze

  INSERT_LABEL = 'AccountMigrationQueries::Insert'.freeze
  UPDATE_LABEL = 'AccountMigrationQueries::Update'.freeze
  DELETE_LABEL = 'AccountMigrationQueries::Delete'.freeze
  DELETE_BY_ACCOUNT_LABEL = 'AccountMigrationQueries::DeleteByAccountId'.freeze

  attribute :id, :integer, limit: 8
  attribute :acct, :string, default: ''
  attribute :followers_count, :integer, limit: 8, default: 0
  attribute :account_id, :integer, limit: 8
  attribute :target_account_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new
  attribute :current_username, :string

  attr_accessor :current_password

  validates :acct, presence: true, domain: { acct: true }
  validate :validate_migration_cooldown
  validate :validate_target_account

  class Collection
    include Enumerable

    def initialize(conditions = {}, order_part: nil, limit_value: nil, offset_value: nil)
      @conditions = conditions.dup
      @order_part = order_part
      @limit_value = limit_value
      @offset_value = offset_value
    end

    def where(conditions = nil, **kwargs)
      conds = (conditions || {}).to_h.symbolize_keys.merge(kwargs)
      dup_collection.tap { |c| c.send(:apply_conditions, conds) }
    end

    def within_cooldown
      where(created_at_gte: AccountMigration.cooldown_duration_ago)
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

    def offset(value)
      dup_collection.tap { |c| c.instance_variable_set(:@offset_value, value.to_i) }
    end

    def includes(*) = self
    def preload(*) = self
    def references(*) = self

    def build(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      attrs[:account_id] ||= @conditions[:account_id] if @conditions[:account_id]
      AccountMigration.new(attrs)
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
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountMigration")
    end

    def find(id)
      record = AccountMigration.find(id)
      if @conditions.empty? || matches?(record)
        record
      else
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountMigration with 'id'=#{id.inspect}"
      end
    end

    def exists?(conditions = nil)
      if conditions.is_a?(Hash)
        where(conditions).exists?
      elsif conditions.nil?
        !to_a.empty?
      else
        AccountMigration.exists?(id: conditions)
      end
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
      rows = AccountMigration.read { |db| AccountMigrationQueries::Collection.variant(*parts).call(db, **binds) }
      rows.map { |row| AccountMigration.from_row(row) }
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
    alias destroy_all delete_all

    private

    def dup_collection
      Collection.new(@conditions, order_part: @order_part, limit_value: @limit_value, offset_value: @offset_value)
    end

    def apply_conditions(conds)
      conds.each do |key, value|
        case key
        when :id then @conditions[:id] = value.to_i
        when :ids then @conditions[:ids] = Array(value).map(&:to_i)
        when :account_id then @conditions[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :account then @conditions[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :created_at
          if value.is_a?(Range) && value.begin
            @conditions[:created_at_gte] = value.begin
          else
            raise ArgumentError, "unsupported AccountMigration created_at #{value.inspect}"
          end
        when :created_at_gte then @conditions[:created_at_gte] = value
        else raise ArgumentError, "unsupported AccountMigration condition #{key.inspect}"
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
      if conds.key?(:created_at_gte)
        parts << :created_at_gte
        binds[:created_after] = conds[:created_at_gte]
      end
      [parts, binds]
    end

    def matches?(record)
      @conditions.all? do |key, value|
        case key
        when :id then record.id == value.to_i
        when :account_id then record.account_id == value.to_i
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

    def cooldown_duration_ago
      Time.current - COOLDOWN_PERIOD
    end

    def within_cooldown
      Collection.new.within_cooldown
    end

    def all = Collection.new
    alias unscoped all

    def where(conditions = nil, **kwargs)
      Collection.new.where(conditions || {}, **kwargs)
    end

    def find(id)
      row = read { |db| AccountMigrationQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountMigration with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountMigration")
    end

    def find_or_initialize_by(attributes)
      find_by(attributes) || new(attributes)
    end

    def find_or_create_by!(attributes)
      find_by(attributes) || create!(attributes)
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

    def count
      read { |db| AccountMigrationQueries::Count.call(db) }
    end

    def delete_all
      all.each(&:destroy)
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

  def self.normalize_value_for(attribute, value)
    return value unless %i(acct current_username).include?(attribute.to_sym) && value.is_a?(String)

    value.strip.delete_prefix('@')
  end

  def acct=(value)
    self[:acct] = self.class.normalize_value_for(:acct, value)
  end

  def current_username=(value)
    self[:current_username] = self.class.normalize_value_for(:current_username, value)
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

  def valid?(context = nil)
    set_target_account if acct.present?
    set_followers_count
    super
  end

  def save_with_challenge(current_user)
    if current_user.encrypted_password.present?
      errors.add(:current_password, :invalid) unless current_user.valid_password?(current_password)
    else
      errors.add(:current_username, :invalid) unless account.username == current_username
    end

    return false unless errors.empty?

    with_redis_lock("account_migration:#{account.id}") do
      save
    end
  end

  def cooldown_at
    created_at + COOLDOWN_PERIOD
  end

  def remaining_cooldown_days
    ((cooldown_at - Time.current) / 1.day).ceil
  end

  def save
    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.now.utc
    row = if new_record?
            self.class.write(INSERT_LABEL) do |db|
              AccountMigrationQueries::Insert.call(
                db, acct: acct.to_s, followers_count: followers_count || 0, account_id:, target_account_id:,
                    created_at: created_at || now, updated_at: now
              )
            end
          else
            self.class.write(UPDATE_LABEL) do |db|
              AccountMigrationQueries::Update.call(
                db, id:, acct: acct.to_s, followers_count: followers_count || 0, account_id:, target_account_id:, updated_at: now
              )
            end
          end
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountMigration with 'id'=#{id.inspect}" unless row

    assign_row(row)
    self
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| AccountMigrationQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'AccountMigration was not destroyed')
  end

  def reload(*)
    row = self.class.read { |db| AccountMigrationQueries::Find.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountMigration with 'id'=#{id.inspect}" unless row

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

  def set_target_account
    self.target_account = ResolveAccountService.new.call(acct, skip_cache: true)
  rescue Webfinger::Error, *Mastodon::HTTP_CONNECTION_ERRORS, Mastodon::Error, Addressable::URI::InvalidURIError
    nil
  end

  def set_followers_count
    self.followers_count = account.followers_count if account
  end

  def validate_target_account
    if target_account.nil?
      errors.add(:acct, I18n.t('migrations.errors.not_found'))
    else
      errors.add(:acct, I18n.t('migrations.errors.missing_also_known_as')) unless Array(target_account.also_known_as).include?(ActivityPub::TagManager.instance.uri_for(account))
      errors.add(:acct, I18n.t('migrations.errors.already_moved')) if account.moved? && account.moved_to_account_id == target_account.id
      errors.add(:acct, I18n.t('migrations.errors.move_to_self')) if account.id == target_account.id
    end
  end

  def validate_migration_cooldown
    errors.add(:base, I18n.t('migrations.errors.on_cooldown')) if account && account.migrations.within_cooldown.exists?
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
end
