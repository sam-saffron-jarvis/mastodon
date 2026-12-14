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

# Replacement for the retired Tombstone ActiveRecord model. Reads and writes are
# named statements in TombstoneQueries. The small compatibility collection and
# update helpers keep the handful of stock callers (account merging, admin
# moderation actions, maintenance specs) working without Active Record.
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
  attribute :created_at, ActiveRecord::Type::DateTime.new
  attribute :updated_at, ActiveRecord::Type::DateTime.new

  attr_writer :account

  validates :uri, presence: true
  validate :account_must_exist

  # The stock association's lazy reader, and a way for `Fabricate(:tombstone)`
  # to assign the associated account record directly.
  def account
    return @account if defined?(@account) && @account
    return nil if account_id.nil?

    @account = Account.find_by(id: account_id)
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  # The explicit collection used by the stock callers:
  # - ProcessAccountService: `Tombstone.where(account_id: id).delete_all`
  # - Account::Merging: `Tombstone.where(account_id: id).reorder(nil).find_each`
  class Collection
    include Enumerable

    def initialize(account_id)
      @account_id = account_id
      @ids = nil
    end

    def reorder(*)
      self
    end

    def delete_all
      Tombstone.send(:write) { |db| TombstoneQueries::DeleteByAccount.call(db, account_id: @account_id) }
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      ids.each do |id|
        row = Tombstone.send(:read) { |db| TombstoneQueries::Find.call(db, id: id) }
        yield Tombstone.from_row(row) if row
      end
    end

    def each(&block)
      return enum_for(:each) unless block

      find_each(&block)
    end

    def to_a
      ids.filter_map do |id|
        row = Tombstone.send(:read) { |db| TombstoneQueries::Find.call(db, id: id) }
        Tombstone.from_row(row) if row
      end
    end
    alias to_ary to_a

    def empty?
      ids.empty?
    end

    private

    def ids
      @ids ||= Tombstone.send(:read) { |db| TombstoneQueries::IdsForAccount.call(db, account_id: @account_id) }
    end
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
        read { |db| !TombstoneQueries::ExistsByUri.call(db, uri: attributes[:uri]).nil? }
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

              read { |db| TombstoneQueries::Find.call(db, id: id) }
            elsif attributes.key?(:uri)
              read { |db| TombstoneQueries::FindByUri.call(db, uri: attributes[:uri]) }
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
      row = read { |db| TombstoneQueries::First.call(db) }
      from_row(row) if row
    end

    def last
      row = read { |db| TombstoneQueries::Last.call(db) }
      from_row(row) if row
    end

    def count
      read { |db| TombstoneQueries::Count.call(db) }
    end

    def where(attributes = {})
      attributes = attributes.symbolize_keys
      if attributes.key?(:account_id) && attributes.size == 1
        Collection.new(attributes[:account_id])
      else
        raise ArgumentError, "Tombstone.where only supports account_id, got #{attributes.inspect}"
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
      record.save ? record : record
    end

    def create!(attributes = nil, &block)
      record = new(attributes, &block)
      record.save!
      record
    end

    # ActivityPub::Activity::Delete and Admin::ModerationAction.
    def find_or_create_by(attributes = nil, **keywords)
      attributes = (attributes || {}).merge(keywords).symbolize_keys
      uri = attributes[:uri]
      account = attributes[:account]
      account_id = attributes[:account_id] || account&.id
      by_moderator = attributes[:by_moderator]

      if uri && account_id
        row = read { |db| TombstoneQueries::FindByUriAndAccount.call(db, uri: uri, account_id: account_id) }
        return from_row(row) if row
      end

      create!(attributes.except(:account).merge(account_id:, by_moderator:))
    end

    def delete_for_account(account_id)
      write { |db| TombstoneQueries::DeleteByAccount.call(db, account_id: account_id) }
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
    row = self.class.read { |db| TombstoneQueries::Find.call(db, id: id) }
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
    @original_attributes = current_attributes
  end

  def current_attributes
    %w(id account_id by_moderator uri created_at updated_at).index_with { |name| public_send(name) }
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now

    @account.save! if @account&.new_record?
    self.account_id ||= @account&.id

    row = self.class.transaction do |db|
      TombstoneQueries::Insert.call(
        db,
        account_id: account_id,
        by_moderator: by_moderator,
        uri: uri,
        created_at: created_at&.floor(6),
        updated_at: updated_at&.floor(6)
      )
    end
    assign_row(row)
    @new_record = false
    @destroyed = false
    @original_attributes = current_attributes
    true
  end

  def update_record
    row = self.class.transaction do |db|
      TombstoneQueries::Update.call(
        db,
        id: id,
        account_id: account_id,
        by_moderator: by_moderator,
        uri: uri,
        updated_at: (updated_at || Time.current).floor(6)
      )
      TombstoneQueries::Find.call(db, id: id)
    end
    assign_row(row)
    @original_attributes = current_attributes
    true
  end

  def delete_row
    if persisted?
      self.class.transaction do |db|
        TombstoneQueries::Delete.call(db, id: id)
      end
    end
    @destroyed = true
    @new_record = false
    self
  end
end
