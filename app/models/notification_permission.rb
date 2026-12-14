# frozen_string_literal: true

# == Schema Information
#
# Table name: notification_permissions
#
#  id              :bigint(8)        not null, primary key
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  account_id      :bigint(8)        not null
#  from_account_id :bigint(8)        not null
#
# Replacement for the retired NotificationPermission ActiveRecord model. Reads
# and writes are named statements in NotificationPermissionQueries.
class NotificationPermission
  include ActiveModel::Model
  include ActiveModel::Attributes

  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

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
  attribute :from_account_id, :integer, limit: 8
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  attr_writer :account, :from_account

  validates :account_id, :from_account_id, presence: true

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

    def where(attributes = {})
      Collection.new.tap { |c| c.apply_where(attributes) }
    end

    def exists?(attributes = nil, **keywords)
      attrs = normalize_attributes((attributes || {}).merge(keywords))
      parts = []
      binds = {}
      if attrs.key?(:account_id)
        parts << :account
        binds[:account_id] = attrs[:account_id]
      end
      if attrs.key?(:from_account_id)
        parts << :from_account
        binds[:from_account_id] = attrs[:from_account_id]
      end
      return false if parts.empty?

      read { |db| !NotificationPermissionQueries::Exists.variant(*parts).call(db, **binds).nil? }
    end

    def find_by(attributes = nil, **keywords)
      attrs = normalize_attributes((attributes || {}).merge(keywords))
      if attrs.key?(:id)
        id = cast_id(attrs[:id])
        row = id && ID_RANGE.cover?(id) ? read { |db| NotificationPermissionQueries::Find.call(db, id: id) } : nil
        return from_row(row) if row
      end
      where(attrs).first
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

    def from_row(row)
      record = new(
        id: row.id,
        account_id: row.account_id,
        from_account_id: row.from_account_id,
        created_at: row.created_at,
        updated_at: row.updated_at
      )
      record.send(:mark_persisted)
      record
    end

    def normalize_attributes(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.key?(:account)
        attrs[:account_id] = resolve_id(attrs.delete(:account))
      end
      if attrs.key?(:from_account)
        attrs[:from_account_id] = resolve_id(attrs.delete(:from_account))
      end
      attrs
    end

    def resolve_id(value)
      return nil if value.nil?
      return value.respond_to?(:id) ? value.id : value.to_i if value.respond_to?(:id)

      # An ActiveRecord relation such as `Account.where(domain: ...)`.
      return value.pluck(:id) if value.respond_to?(:pluck)

      value.to_i
    end

    def cast_id(value)
      ID_TYPE.cast(value)
    rescue ActiveModel::RangeError
      nil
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

  class Collection
    include Enumerable

    def initialize
      @filters = {}
    end

    def apply_where(attributes)
      attrs = NotificationPermission.normalize_attributes(attributes)
      @filters[:account_id] = Array(attrs[:account_id]).map(&:to_i) if attrs.key?(:account_id)
      @filters[:from_account_id] = Array(attrs[:from_account_id]).map(&:to_i) if attrs.key?(:from_account_id)
      self
    end

    def where(attributes = {})
      apply_where(attributes) unless attributes.empty?
      self
    end

    def reorder(*)
      self
    end

    def in_batches(*)
      self
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      @loaded ||= load
    end
    alias to_ary to_a

    def delete_all
      parts, binds = query_parts
      NotificationPermission.write { |db| NotificationPermissionQueries::Delete.variant(*parts).call(db, **binds) }
    end

    def destroy_all
      rows = to_a
      rows.each(&:destroy)
      rows
    end

    def first(*) = to_a.first(*)
    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def size = to_a.size
    alias length size
    def count = to_a.size

    def ==(other)
      to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    end
    alias eql? ==

    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def query_parts
      parts = []
      binds = {}
      if @filters.key?(:account_id)
        parts << :account
        binds[:account_id] = @filters[:account_id].first
      end
      if @filters.key?(:from_account_id)
        value = @filters[:from_account_id]
        if value.size > 1
          parts << :from_accounts
          binds[:from_account_ids] = value
        else
          parts << :from_account
          binds[:from_account_id] = value.first
        end
      end
      [parts, binds]
    end

    def load
      parts, binds = query_parts
      rows = NotificationPermission.read { |db| NotificationPermissionQueries::Rows.variant(*parts).call(db, **binds) }
      rows.map { |row| NotificationPermission.from_row(row) }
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

  def from_account
    return @from_account if defined?(@from_account) && @from_account
    return nil if from_account_id.nil?

    @from_account = Account.find_by(id: from_account_id)
  end

  def from_account=(value)
    @from_account = value
    self.from_account_id = value&.id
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
    @from_account.save! if @from_account&.new_record?
    self.account_id ||= @account&.id
    self.from_account_id ||= @from_account&.id
    return false unless valid?

    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now
    row = self.class.transaction do |db|
      NotificationPermissionQueries::Insert.call(
        db,
        account_id: account_id,
        from_account_id: from_account_id,
        created_at: created_at&.floor(6),
        updated_at: updated_at&.floor(6)
      )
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

  def update_attribute(name, value)
    public_send("#{name}=", value)
    self.updated_at = Time.current.floor(6)
    row = self.class.transaction do |db|
      NotificationPermissionQueries::Update.call(db, id: id, account_id: account_id, from_account_id: from_account_id, updated_at: updated_at&.floor(6))
    end
    assign_row(row)
    true
  end

  def destroy
    if persisted?
      self.class.transaction { |db| NotificationPermissionQueries::DeleteById.call(db, id: id) }
    end
    @destroyed = true
    @new_record = false
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| NotificationPermissionQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find NotificationPermission with 'id'=#{id.inspect}" unless row

    assign_row(row)
    @new_record = false
    @destroyed = false
    self
  end

  private

  def assign_row(row)
    self.id = row.id
    self.account_id = row.account_id
    self.from_account_id = row.from_account_id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
  end

  def mark_persisted
    @new_record = false
    @destroyed = false
  end
end
