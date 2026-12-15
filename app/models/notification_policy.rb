# frozen_string_literal: true

# == Schema Information
#
# Table name: notification_policies
#
#  id                   :bigint(8)        not null, primary key
#  for_bots             :integer          default("accept"), not null
#  for_limited_accounts :integer          default("filter"), not null
#  for_new_accounts     :integer          default("accept"), not null
#  for_not_followers    :integer          default("accept"), not null
#  for_not_following    :integer          default("accept"), not null
#  for_private_mentions :integer          default("filter"), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  account_id           :bigint(8)        not null
#
# Replacement for the retired NotificationPolicy ActiveRecord model. Reads and
# writes are named statements in NotificationPolicyQueries.
class NotificationPolicy
  include ActiveModel::Model
  include ActiveModel::Attributes

  ENUM_VALUES = { 'accept' => 0, 'filter' => 1, 'drop' => 2 }.freeze

  class EnumType < ActiveModel::Type::Value
    def initialize(name)
      @name = name
      super()
    end

    def type = :string

    def cast(value)
      return if value.nil? || value == ''

      key = value.to_s
      return key if ENUM_VALUES.key?(key)

      if value.is_a?(Integer)
        found = ENUM_VALUES.key(value.to_i)
        return found if found
      end

      raise ArgumentError, "'#{value}' is not a valid #{@name}"
    end

    def serialize(value)
      cast(value)
    end

    def assert_valid_value(value)
      cast(value)
    end
  end

  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  ID_RANGE = (-(1 << 63)..((1 << 63) - 1))
  MAX_MEANINGFUL_COUNT = 100

  PG_ERRORS = {
    PG::UniqueViolation => Mastodon::Persistence::RecordNotUnique,
    PG::NotNullViolation => Mastodon::Persistence::NotNullViolation,
    PG::ForeignKeyViolation => Mastodon::Persistence::InvalidForeignKey,
    PG::CheckViolation => Mastodon::Persistence::CheckViolation,
    PG::ExclusionViolation => Mastodon::Persistence::ExclusionViolation,
    PG::NumericValueOutOfRange => Mastodon::Persistence::RangeError,
    PG::StringDataRightTruncation => Mastodon::Persistence::ValueTooLong,
    PG::TRSerializationFailure => Mastodon::Persistence::SerializationFailure,
    PG::TRDeadlockDetected => Mastodon::Persistence::Deadlocked,
    PG::QueryCanceled => Mastodon::Persistence::QueryCanceled,
  }.freeze

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :for_bots, EnumType.new(:for_bots), default: 'accept'
  attribute :for_limited_accounts, EnumType.new(:for_limited_accounts), default: 'filter'
  attribute :for_new_accounts, EnumType.new(:for_new_accounts), default: 'accept'
  attribute :for_not_followers, EnumType.new(:for_not_followers), default: 'accept'
  attribute :for_not_following, EnumType.new(:for_not_following), default: 'accept'
  attribute :for_private_mentions, EnumType.new(:for_private_mentions), default: 'filter'
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  attr_reader :pending_requests_count, :pending_notifications_count
  attr_writer :account

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def count
      read { |db| NotificationPolicyQueries::Count.call(db) }
    end

    # There is at most one notification policy per account.
    def where(account:)
      Array.wrap(find_by(account:))
    end

    def find_by(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).symbolize_keys
      account_id = resolve_account_id(attrs)
      return nil if account_id.nil?

      row = read { |db| NotificationPolicyQueries::FindByAccount.call(db, account_id: account_id) }
      from_row(row) if row
    end

    def find_or_initialize_by(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).symbolize_keys
      record = find_by(attrs)
      return record if record

      account = attrs[:account]
      account_id = resolve_account_id(attrs)
      new(account_id: account_id).tap { |policy| policy.account = account if account && !account.respond_to?(:pluck) }
    end

    def create(attributes = nil)
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = nil)
      record = new(attributes)
      record.save!
      record
    end

    # Used by NativeNotificationPolicy to hydrate a read-only snapshot from
    # `to_jsonb(notification_policies)`.
    def instantiate(attributes)
      attrs = attributes.to_h.each_with_object({}) { |(key, value), out| out[key.to_s] = value }
      record = new(attrs)
      record.send(:mark_persisted)
      record
    end

    def resolve_account_id(attrs)
      if attrs.key?(:account_id)
        attrs[:account_id]&.to_i
      elsif attrs[:account].respond_to?(:id)
        attrs[:account].id
      elsif attrs[:account].respond_to?(:pluck)
        attrs[:account].pluck(:id).first
      end
    end

    def from_row(row)
      record = new(
        id: row.id,
        account_id: row.account_id,
        for_bots: row.for_bots,
        for_limited_accounts: row.for_limited_accounts,
        for_new_accounts: row.for_new_accounts,
        for_not_followers: row.for_not_followers,
        for_not_following: row.for_not_following,
        for_private_mentions: row.for_private_mentions,
        created_at: row.created_at,
        updated_at: row.updated_at
      )
      record.send(:mark_persisted)
      record
    end

    def read(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def transaction(&block)
      translate_errors { Qsql.source.transaction(connection_owner: ApplicationRecord, &block) }
    end

    def translate_errors
      yield
    rescue PG::Error => e
      target = PG_ERRORS.find { |pg_class, _| pg_class === e }&.last
      raise unless target

      raise target, "#{e.class}: #{e.message}"
    end
  end

  def account
    return @account if defined?(@account) && @account
    return nil if account_id.nil?

    @account = Account.find_by(id: account_id)
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def summarize!
    counts = read_summary
    @pending_requests_count = counts&.pending_requests_count.to_i
    @pending_notifications_count = counts&.pending_notifications_count.to_i
  end

  # Compat helpers with V1
  def filter_not_following=(value)
    self.for_not_following = value ? :filter : :accept
  end

  def filter_not_followers=(value)
    self.for_not_followers = value ? :filter : :accept
  end

  def filter_new_accounts=(value)
    self.for_new_accounts = value ? :filter : :accept
  end

  def filter_private_mentions=(value)
    self.for_private_mentions = value ? :filter : :accept
  end

  def filter_bots=(value)
    self.for_bots = value ? :filter : :accept
  end

  def persisted?
    !(@new_record || @destroyed)
  end

  def new_record?
    @new_record
  end

  def destroyed?
    @destroyed
  end

  def save
    @account.save! if @account&.new_record?
    self.account_id ||= @account&.id
    return false if account_id.nil?

    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now
    if persisted?
      row = self.class.transaction do |db|
        NotificationPolicyQueries::Update.call(db, id: id, **enum_binds, updated_at: updated_at&.floor(6))
      end
    else
      row = self.class.transaction do |db|
        NotificationPolicyQueries::Insert.call(
          db,
          account_id: account_id,
          for_bots: enum_value(for_bots),
          for_limited_accounts: enum_value(for_limited_accounts),
          for_new_accounts: enum_value(for_new_accounts),
          for_not_followers: enum_value(for_not_followers),
          for_not_following: enum_value(for_not_following),
          for_private_mentions: enum_value(for_private_mentions),
          created_at: created_at&.floor(6),
          updated_at: updated_at&.floor(6)
        )
      end
    end
    assign_row(row)
    @new_record = false
    @destroyed = false
    true
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    assign_attributes(attributes)
    save!
    true
  end

  def destroy
    if persisted?
      self.class.transaction { |db| NotificationPolicyQueries::Delete.call(db, id: id) }
    end
    @destroyed = true
    @new_record = false
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| NotificationPolicyQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find NotificationPolicy with 'id'=#{id.inspect}" unless row

    assign_row(row)
    @new_record = false
    @destroyed = false
    self
  end

  def to_param
    id&.to_s
  end

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  private

  def enum_value(name)
    ENUM_VALUES.fetch(name.to_s) unless name.nil?
  end

  def enum_binds
    {
      for_bots: enum_value(for_bots),
      for_limited_accounts: enum_value(for_limited_accounts),
      for_new_accounts: enum_value(for_new_accounts),
      for_not_followers: enum_value(for_not_followers),
      for_not_following: enum_value(for_not_following),
      for_private_mentions: enum_value(for_private_mentions),
    }
  end

  def read_summary
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NativeNotificationPolicyQueries::Summary.call(db, account_id: account_id)
    end
  end

  def assign_row(row)
    self.id = row.id
    self.account_id = row.account_id
    self.for_bots = row.for_bots
    self.for_limited_accounts = row.for_limited_accounts
    self.for_new_accounts = row.for_new_accounts
    self.for_not_followers = row.for_not_followers
    self.for_not_following = row.for_not_following
    self.for_private_mentions = row.for_private_mentions
    self.created_at = row.created_at
    self.updated_at = row.updated_at
  end

  def mark_persisted
    @new_record = false
    @destroyed = false
  end
end

%w(for_not_following for_not_followers for_new_accounts for_private_mentions for_limited_accounts for_bots).each do |attribute|
  suffix = attribute.delete_prefix('for_')
  NotificationPolicy.class_eval do
    define_method("accept_#{suffix}?") { public_send(attribute) == 'accept' }
    define_method("filter_#{suffix}?") { public_send(attribute) == 'filter' }
    define_method("drop_#{suffix}?") { public_send(attribute) == 'drop' }
  end
end
