# frozen_string_literal: true

# Replacement for the retired RelayPreference ActiveRecord model. Reads and
# writes are named statements in RelayPreferenceQueries.
class RelayPreference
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
      read { |db| RelayPreferenceQueries::Rows.variant(:account).call(db, account_id:) }.map { |row| from_row(row) }
    end

    def where(attributes = {})
      Collection.new.tap { |c| c.apply_where(attributes) }
    end

    def includes(*)
      where({})
    end

    def find_by(attributes = nil, **keywords)
      attributes = (attributes || {}).merge(keywords).symbolize_keys
      row = if attributes.key?(:id)
              id = cast_id(attributes[:id])
              return nil unless id && ID_RANGE.cover?(id)

              read { |db| RelayPreferenceQueries::Find.call(db, id: id) }
            elsif attributes.key?(:relay) && attributes.key?(:account)
              relay_id = attributes[:relay].respond_to?(:id) ? attributes[:relay].id : attributes[:relay]
              account_id = attributes[:account].respond_to?(:id) ? attributes[:account].id : attributes[:account]
              read { |db| RelayPreferenceQueries::FindByRelayAndAccount.call(db, relay_id: relay_id, account_id: account_id) }
            end
      from_row(row) if row
    end

    def create!(attributes = nil, &block)
      record = new(attributes, &block)
      record.save!
      record
    end

    def upsert(attributes, unique_by: nil)
      attrs = attributes.symbolize_keys
      row = transaction do |db|
        RelayPreferenceQueries::Upsert.call(
          db,
          account_id: attrs[:account_id]&.to_i,
          relay_id: attrs[:relay_id]&.to_i,
          enabled: !!attrs[:enabled],
          now: Time.current.floor(6)
        )
      end
      from_row(row)
    end

    def upsert_all(rows, unique_by: nil)
      rows = rows.to_a
      return if rows.empty?

      now = Time.current.floor(6)
      transaction do |db|
        RelayPreferenceQueries::UpsertAll.call(
          db,
          account_ids: rows.map { |row| (row[:account_id] || row['account_id']).to_i },
          relay_ids: rows.map { |row| (row[:relay_id] || row['relay_id']).to_i },
          enableds: rows.map { |row| !!(row[:enabled] || row['enabled']) },
          now: now
        )
      end
    end

    def find(id)
      record = find_by(id: id)
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find RelayPreference with 'id'=#{id.inspect}"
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
      @exclude_relay_ids = nil
      @preload_relay = false
    end

    def apply_where(attributes)
      attributes.to_h.symbolize_keys.each do |key, value|
        case key
        when :account
          @filters[:account_id] = value.respond_to?(:id) ? value.id : value
        when :relay
          @filters[:relay_id] = value.respond_to?(:id) ? value.id : value
        when :relay_id
          @filters[:relay_ids] = Array(value).map { |v| v.respond_to?(:id) ? v.id : v }
        when :enabled
          @filters[:enabled] = !!value
        when :id
          @filters[:id] = value
        else
          raise ArgumentError, "Unsupported RelayPreference.where key: #{key.inspect}"
        end
      end
      self
    end

    def where(attributes = {})
      apply_where(attributes) unless attributes.empty?
      self
    end

    def not(attributes)
      if attributes.key?(:relay_id)
        @exclude_relay_ids = Array(attributes[:relay_id]).map { |v| v.respond_to?(:id) ? v.id : v }
      end
      self
    end

    def includes(*names)
      @preload_relay = true if names.map(&:to_sym).include?(:relay)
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

    def pluck(column)
      raise ArgumentError, "Unsupported pluck column: #{column}" unless column.to_sym == :relay_id

      to_a.map(&:relay_id)
    end

    def count
      load.size
    end

    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def size = to_a.size
    alias length size

    def ==(other)
      to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    end
    alias eql? ==

    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def load
      parts = []
      args = {}
      if @filters.key?(:account_id)
        parts << :account
        args[:account_id] = @filters[:account_id]
      end
      if @filters.key?(:relay_id)
        parts << :relay
        args[:relay_id] = @filters[:relay_id]
      end
      if @filters.key?(:enabled)
        parts << :enabled
        args[:enabled] = @filters[:enabled]
      end
      if @filters.key?(:relay_ids)
        parts << :relay_ids
        args[:relay_ids] = @filters[:relay_ids]
      end
      unless @exclude_relay_ids.nil?
        parts << :exclude_relay_ids
        args[:exclude_relay_ids] = @exclude_relay_ids
      end

      rows = RelayPreference.read { |db| RelayPreferenceQueries::Rows.variant(*parts).call(db, **args) }
      records = rows.map { |row| RelayPreference.from_row(row) }
      if @preload_relay && records.any?
        # Relays are few; each record reads its relay through the explicit
        # Relay statement, preserving the association's lazy load.
        records.each { |record| record.send(:load_relay) }
      end
      records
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

    @relay = Relay.find_by(id: relay_id)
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

  def update!(attributes = {})
    assign_attributes(attributes)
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

  def load_relay
    relay
  end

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
