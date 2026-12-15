# frozen_string_literal: true

# == Schema Information
#
# Table name: tombstones
#
#  id           :bigint(8)        not null, primary key
#  by_moderator :boolean
#  uri          :string           not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  account_id   :bigint(8)        not null
#

# Records remote deletions and moderation removals so a delayed Create cannot
# recreate a deleted object.
class Tombstone
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Validations::Callbacks
  extend ActiveModel::Naming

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
  attribute :by_moderator, :boolean
  attribute :uri, :string
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :uri, presence: true
  validate :account_must_exist

  # The stock association's lazy reader, and a way for `Fabricate(:tombstone)`
  # to assign the associated account record directly.
  def account
    return @account if @account && (@account.id == account_id || (new_record? && account_id.nil?))

    @account = account_id && Account.find_by(id: account_id)
  end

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

    # `Tombstone.exists?(uri: ...)` (ActivityPub::Activity::Create).
    # Also supports `exists?(id)` for Rails-style callers/tests.
    def exists?(id_or_attributes = nil, **attributes)
      if attributes.empty? && !id_or_attributes.is_a?(Hash)
        return !find_by(id: id_or_attributes).nil?
      end

      attributes = attributes.merge(id_or_attributes) if id_or_attributes.is_a?(Hash)
      if attributes.key?(:uri)
        read { |db| !Tombstones::Queries::ExistsByUri.call(db, uri: attributes[:uri]).nil? }
      elsif attributes.key?(:id)
        !find_by(id: attributes[:id]).nil?
      else
        false
      end
    end

    def find_by(attributes)
      attributes = attributes.symbolize_keys
      row = if attributes.key?(:id)
              id = cast_id(attributes[:id])
              return nil if id.nil? || !ID_RANGE.cover?(id)

              read { |db| Tombstones::Queries::Find.call(db, id: id) }
            elsif attributes.key?(:uri)
              read { |db| Tombstones::Queries::FindByUri.call(db, uri: attributes[:uri]) }
            else
              return nil
            end
      from_row(row) if row
    end

    def find(id)
      raw = id.respond_to?(:id) ? id.id : id
      record = find_by(id: raw)
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Tombstone with 'id'=#{raw.inspect}"
    end

    def first
      row = read { |db| Tombstones::Queries::First.call(db) }
      from_row(row) if row
    end

    def last
      row = read { |db| Tombstones::Queries::Last.call(db) }
      from_row(row) if row
    end

    def count
      read { |db| Tombstones::Queries::Count.call(db) }
    end

    # Kept for the shared account merge dispatcher. Return an explicit scan,
    # not a relation; merge keeps each row's existing update lifecycle.
    def where(attributes)
      attributes = attributes.symbolize_keys
      raise ArgumentError, 'Tombstone.where only supports account_id' unless attributes.keys == [:account_id]

      each_for_account(attributes.fetch(:account_id))
    end

    def each_for_account(account_id)
      return enum_for(__method__, account_id) unless block_given?

      after_id = nil
      limit = 1_000
      query = Tombstones::Queries::AccountPage
      loop do
        rows = read do |db|
          if after_id
            query.variant(:after).call(db, account_id: account_id, after_id: after_id, limit: limit)
          else
            query.call(db, account_id: account_id, limit: limit)
          end
        end
        rows.each { |row| yield from_row(row) }
        break if rows.size < limit

        after_id = rows.last.id
      end
    end

    def new(attributes = nil, &block)
      record = super
      record.send(:assign_associations, attributes)
      block&.call(record)
      record
    end

    def create(attributes = nil, &block)
      record = new(attributes, &block)
      record.save
      record
    end

    def create!(attributes = nil, &block)
      record = new(attributes, &block)
      record.save!
      record
    end

    # ActivityPub::Activity::Delete and Admin::ModerationAction.
    def find_or_create_by(attributes = nil, **keywords)
      attributes = (attributes || {}).merge(keywords).symbolize_keys
      record = new(attributes)
      if record.uri && record.account_id
        binds = { uri: record.uri, account_id: record.account_id }
        query = Tombstones::Queries::FindByUriAndAccount
        if attributes.key?(:by_moderator)
          query = query.variant(:by_moderator)
          binds[:by_moderator] = record.by_moderator
        end

        row = read { |db| query.call(db, **binds) }
        return from_row(row) if row
      end

      record.save
      record
    end

    def delete_for_account(account_id)
      write { |db| Tombstones::Queries::DeleteByAccount.call(db, account_id: account_id) }
    end

    def from_row(row)
      record = new(
        id: row.id,
        account_id: row.account_id,
        by_moderator: row.by_moderator,
        uri: row.uri,
        created_at: row.created_at,
        updated_at: row.updated_at
      )
      record.send(:mark_persisted)
      record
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

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def save(validate: true)
    return false if validate && !valid?

    persisted? ? update_record : insert_record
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

  def update_attribute(name, value)
    public_send("#{name}=", value)
    self.updated_at = Time.current.floor(6)
    save(validate: false) || raise(Mastodon::Persistence::RecordNotSaved.new('Failed to save the record', self))
    true
  end

  def destroy
    delete_row
    self
  end

  def destroy!
    delete_row
    self
  end

  def reload
    row = self.class.read { |db| Tombstones::Queries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Tombstone with 'id'=#{id.inspect}" unless row

    assign_row(row)
    @account = nil
    @new_record = false
    @destroyed = false
    self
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

  def to_param
    id&.to_s
  end

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def ==(other)
    return true if equal?(other)

    other.is_a?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def account_must_exist
    errors.add(:account, :blank) if account.nil?
  end

  def assign_associations(attributes)
    return unless attributes.is_a?(Hash) && attributes.key?(:account)

    self.account = attributes[:account]
  end

  def assign_row(row)
    self.id = row.id
    self.account_id = row.account_id
    self.by_moderator = row.by_moderator
    self.uri = row.uri
    self.created_at = row.created_at
    self.updated_at = row.updated_at
  end

  def mark_persisted
    @new_record = false
    @destroyed = false
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now

    row = self.class.transaction do |db|
      owner = account
      owner.save! if owner&.new_record?
      self.account_id ||= owner&.id
      Tombstones::Queries::Insert.call(
        db,
        account_id: account_id,
        by_moderator: by_moderator,
        uri: uri,
        created_at: created_at&.floor(6),
        updated_at: updated_at&.floor(6)
      )
    end
    assign_row(row)
    mark_persisted
    true
  end

  def update_record
    row = self.class.transaction do |db|
      Tombstones::Queries::Update.call(
        db,
        id: id,
        account_id: account_id,
        by_moderator: by_moderator,
        uri: uri,
        updated_at: Time.current.floor(6)
      )
    end
    return false unless row

    assign_row(row)
    true
  end

  def delete_row
    if persisted?
      self.class.transaction do |db|
        Tombstones::Queries::Delete.call(db, id: id)
      end
    end
    @destroyed = true
    @new_record = false
    self
  end
end
