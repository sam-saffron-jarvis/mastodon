# frozen_string_literal: true

# Replacement for the retired RelayPreference ActiveRecord model. Reads and
# writes are named statements in RelayPreferenceQueries.
class RelayPreference
  include ActiveModel::Model
  include ActiveModel::Attributes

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
  attribute :relay_id, :integer, limit: 8
  attribute :enabled, :boolean, default: false
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  validates :account, :relay, presence: true

  attr_writer :account, :relay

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

    def for_account(account_id)
      read { |db| RelayPreferenceQueries::ForAccount.call(db, account_id:) }.map { |row| from_row(row) }
    end

    def enabled_relay_ids(account_id)
      read { |db| RelayPreferenceQueries::EnabledRelayIds.call(db, account_id:) }
    end

    def for_account_and_relay(account_id, relay_id)
      row = read { |db| RelayPreferenceQueries::FindByRelayAndAccount.call(db, account_id:, relay_id:) }
      from_row(row) if row
    end

    def create!(attributes = nil, &block)
      record = new(attributes, &block)
      record.save!
      record
    end

    def opt_out!(account_id, relay_id)
      transaction do |db|
        RelayPreferenceQueries::Upsert.call(db, account_id:, relay_id:, now: Time.current.floor(6))
      end
    end

    def opt_in_to_relays!(account_id, relay_ids)
      return if relay_ids.empty?

      transaction do |db|
        RelayPreferenceQueries::UpsertAll.call(db, account_id:, relay_ids:, now: Time.current.floor(6))
      end
    end

    def from_row(row)
      record = new(
        id: row.id,
        account_id: row.account_id,
        relay_id: row.relay_id,
        enabled: row.enabled,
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

  def relay
    return @relay if defined?(@relay) && @relay
    return nil if relay_id.nil?

    @relay = Relay.lookup(relay_id)
  end

  def relay=(value)
    @relay = value
    self.relay_id = value&.id
  end

  def enabled?
    !!enabled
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
    return false if persisted? || !valid?

    insert_record
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def set_enabled!(value)
    self.enabled = value
    self.updated_at = Time.current.floor(6)
    row = self.class.transaction do |db|
      RelayPreferenceQueries::Update.call(db, id: id, enabled: !!enabled, updated_at: updated_at&.floor(6))
    end
    assign_row(row)
    true
  end

  def destroy
    self.class.transaction { |db| RelayPreferenceQueries::Delete.call(db, id: id) }
    @destroyed = true
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| RelayPreferenceQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find RelayPreference with 'id'=#{id.inspect}" unless row

    assign_row(row)
    @new_record = false
    @destroyed = false
    self
  end

  private

  def assign_row(row)
    self.id = row.id
    self.account_id = row.account_id
    self.relay_id = row.relay_id
    self.enabled = row.enabled
    self.created_at = row.created_at
    self.updated_at = row.updated_at
  end

  def mark_persisted
    @new_record = false
    @destroyed = false
  end

  def insert_record
    @account.save! if @account&.new_record?
    @relay.save! if @relay&.new_record?
    self.account_id ||= @account&.id
    self.relay_id ||= @relay&.id
    row = self.class.transaction do |db|
      RelayPreferenceQueries::Insert.call(
        db,
        account_id: account_id,
        relay_id: relay_id,
        enabled: !!enabled,
        now: Time.current.floor(6)
      )
    end
    assign_row(row)
    @new_record = false
    @destroyed = false
    true
  end
end
