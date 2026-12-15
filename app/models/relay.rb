# frozen_string_literal: true

# Replacement for the retired Relay ActiveRecord model. Reads and writes are
# named statements in RelayQueries.
class Relay
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Attributes::Normalization

  class EnumType < ActiveModel::Type::Value
    def initialize(map)
      @map = map
      super()
    end

    def type = :string

    def cast(value)
      return if value.nil?

      key = value.to_s
      return key if @map.key?(key)

      by_value = @map.key(value.to_i) if value.is_a?(Integer) || key.match?(/\A\d+\z/)
      by_value || key
    end

    def serialize(value)
      cast(value)
    end
  end

  STATES = { 'idle' => 0, 'pending' => 1, 'accepted' => 2, 'rejected' => 3 }.freeze
  DIRECTIONS = { 'bidirectional' => 0, 'broadcast' => 1 }.freeze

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
  attribute :direction, EnumType.new(DIRECTIONS), default: 'bidirectional'
  attribute :state, EnumType.new(STATES), default: 'idle'
  attribute :inbox_url, :string, default: ''
  attribute :requires_opt_in, :boolean, default: false
  attribute :uri, :string, default: ''
  attribute :follow_activity_id, :string
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :acct, :string

  attr_writer :account

  validates :acct, presence: true, on: :preflight
  validates :uri, presence: true, on: :create
  validate :uri_uniqueness, on: :create
  validates :inbox_url, :account_id, presence: true, on: :create
  validates :direction, inclusion: { in: DIRECTIONS.keys }
  validates :state, inclusion: { in: STATES.keys }

  normalizes :acct, with: ->(str) { str.strip.gsub(/\A@/, '') }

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

    def states = STATES
    def directions = DIRECTIONS

    def enabled_opt_in
      rows_for(accepted: true, requires_opt_in: true, bidirectional: false, account_id: nil).map { |row| from_row(row) }
    end

    def enabled
      Collection.new.tap { |c| c.enabled! }
    end

    def may_forward_to_mastodon
      Collection.new.tap { |c| c.bidirectional! }
    end

    def where(attributes = {})
      Collection.new.tap { |c| c.apply_where(attributes) }
    end

    def includes(*)
      Collection.new
    end

    def all
      Collection.new
    end

    def find_by(attributes = nil, **keywords)
      attributes = (attributes || {}).merge(keywords).symbolize_keys
      row = if attributes.key?(:id)
              id = cast_id(attributes[:id])
              return nil unless id && ID_RANGE.cover?(id)

              read { |db| RelayQueries::Find.call(db, id: id) }
            elsif attributes.key?(:account)
              account_id = attributes[:account].respond_to?(:id) ? attributes[:account].id : attributes[:account]
              read { |db| RelayQueries::FindByAccount.call(db, account_id: account_id) }
            elsif attributes.key?(:follow_activity_id)
              read { |db| RelayQueries::FindByFollowActivityId.call(db, follow_activity_id: attributes[:follow_activity_id]) }
            end
      from_row(row) if row
    end

    def find(id)
      raw = id.respond_to?(:id) ? id.id : id
      record = find_by(id: raw)
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Relay with 'id'=#{raw.inspect}"
    end

    def count
      all.to_a.size
    end

    def from_row(row)
      record = new(
        id: row.id,
        account_id: row.account_id,
        direction: row.direction,
        state: row.state,
        inbox_url: row.inbox_url,
        requires_opt_in: row.requires_opt_in,
        uri: row.uri,
        follow_activity_id: row.follow_activity_id,
        created_at: row.created_at,
        updated_at: row.updated_at
      )
      record.send(:mark_persisted)
      record
    end

    def rows_for(accepted:, bidirectional:, requires_opt_in:, account_id:)
      parts = []
      args = {}
      parts << :accepted if accepted
      parts << :bidirectional if bidirectional
      parts << :requires_opt_in if requires_opt_in
      unless account_id.nil?
        parts << :for_account
        args[:account_id] = account_id
      end
      read { |db| RelayQueries::Relays.variant(*parts).call(db, **args) }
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

  # Explicit collection for the stock scope chains:
  # enabled/where(requires_opt_in: true)/includes(:account)/for_account(id)/
  # pluck(:inbox_url)/find_by(account:)/any?/each/first.
  class Collection
    include Enumerable

    def initialize
      @filters = { accepted: false, bidirectional: false, requires_opt_in: false, account_id: nil, preload_accounts: false }
    end

    def where(attributes = {})
      apply_where(attributes) unless attributes.empty?
      self
    end

    def enabled!
      @filters[:accepted] = true
      @loaded = nil
      self
    end

    def enabled
      dup_with(accepted: true)
    end

    def bidirectional!
      @filters[:bidirectional] = true
      @loaded = nil
      self
    end

    def apply_where(attributes)
      attributes.to_h.symbolize_keys.each do |key, value|
        case key
        when :requires_opt_in
          @filters[:requires_opt_in] = !!value
        when :state
          @filters[:accepted] = value.to_s == 'accepted' if value.to_s == 'accepted'
        when :direction
          @filters[:bidirectional] = value.to_s == 'bidirectional'
        else
          raise ArgumentError, "Unsupported Relay.where key: #{key.inspect}"
        end
      end
      @loaded = nil
      self
    end

    def for_account(account_id)
      dup_with(account_id: account_id)
    end

    def includes(*names)
      return dup_with(preload_accounts: true) if names.map(&:to_sym) == [:account]

      self
    end

    def find_by(attributes = {})
      attributes.symbolize_keys.tap do |copy|
        account = attributes[:account]
        copy[:account] = account.respond_to?(:id) ? account.id : account if attributes.key?(:account)
      end.then do |attrs|
        if attrs.key?(:account)
          Collection.new.tap do |c|
            c.instance_variable_set(:@filters, @filters.merge(account_id: attrs[:account]))
            c.instance_variable_set(:@limit_one, true)
          end.to_a.first
        elsif attrs.key?(:id)
          Relay.find_by(id: attrs[:id])
        elsif attrs.key?(:follow_activity_id)
          Relay.find_by(follow_activity_id: attrs[:follow_activity_id])
        end
      end
    end

    def pluck(column)
      raise ArgumentError, "Unsupported pluck column: #{column}" unless column.to_sym == :inbox_url

      to_a.map(&:inbox_url)
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      @loaded ||= load
    end
    alias to_ary to_a

    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def size = to_a.size
    alias length size
    def count = to_a.size
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def [](index) = to_a[index]
    def map(&block) = to_a.map(&block)

    def ==(other)
      to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    end
    alias eql? ==

    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def dup_with(changes)
      Collection.new.tap do |copy|
        copy.instance_variable_set(:@filters, @filters.merge(changes))
      end
    end

    def load
      rows = Relay.rows_for(
        accepted: @filters[:accepted],
        bidirectional: @filters[:bidirectional],
        requires_opt_in: @filters[:requires_opt_in],
        account_id: @filters[:account_id]
      )
      records = rows.map { |row| Relay.from_row(row) }
      if @filters[:preload_accounts] && records.any?
        accounts = Account.where(id: records.filter_map(&:account_id).uniq).index_by(&:id)
        records.each { |record| record.send(:assign_account, accounts[record.account_id]) }
      end
      @limit_one ? records.first(1) : records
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

  def accepted? = state == 'accepted'
  alias enabled? accepted?
  def pending? = state == 'pending'
  def idle? = state == 'idle'
  def rejected? = state == 'rejected'
  def bidirectional? = direction == 'bidirectional'
  def broadcast? = direction == 'broadcast'
  def requires_opt_in? = !!requires_opt_in

  def display_name
    account.display_name
  end

  def note
    account.note
  end

  def to_log_human_identifier
    uri
  end

  def valid?(context = nil)
    super(context || (new_record? ? :create : :update))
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

  def destroy
    disable! if accepted?
    self.class.transaction do |db|
      RelayQueries::DeletePreferences.call(db, relay_id: id)
      RelayQueries::Delete.call(db, id: id)
    end
    @destroyed = true
    @new_record = false
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| RelayQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Relay with 'id'=#{id.inspect}" unless row

    assign_row(row)
    @new_record = false
    @destroyed = false
    self
  end

  def enable!
    activity = ActivityPub::ActivityPresenter.new(id: ActivityPub::TagManager.instance.generate_uri_for(nil), actor: some_local_account)
    payload = ActiveModelSerializers::SerializableResource.new(activity, serializer: ActivityPub::Relay::FollowSerializer, adapter: ActivityPub::Adapter).to_json

    update!(state: 'pending', follow_activity_id: activity.id)
    reset_delivery_tracker
    ActivityPub::DeliveryWorker.perform_async(payload, some_local_account.id, inbox_url)
  end

  def disable!
    original_activity = ActivityPub::ActivityPresenter.new(id: follow_activity_id, actor: some_local_account)
    activity = ActivityPub::ActivityPresenter.new(id: ActivityPub::TagManager.instance.generate_uri_for(nil), object: original_activity, actor: some_local_account)
    payload = ActiveModelSerializers::SerializableResource.new(activity, serializer: ActivityPub::Relay::UndoFollowSerializer, adapter: ActivityPub::Adapter).to_json

    update!(state: 'idle', follow_activity_id: nil)
    reset_delivery_tracker
    ActivityPub::DeliveryWorker.perform_async(payload, some_local_account.id, inbox_url)
  end

  private

  def some_local_account
    @some_local_account ||= Account.representative
  end

  def reset_delivery_tracker
    DeliveryFailureTracker.reset!(inbox_url)
  end

  def assign_account(value)
    @account = value
  end

  def uri_uniqueness
    errors.add(:uri, :taken) if self.class.read { |db| !RelayQueries::ExistsByUri.call(db, uri: uri).nil? }
  end

  def assign_row(row)
    self.id = row.id
    self.account_id = row.account_id
    self.direction = row.direction
    self.state = row.state
    self.inbox_url = row.inbox_url
    self.requires_opt_in = row.requires_opt_in
    self.uri = row.uri
    self.follow_activity_id = row.follow_activity_id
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
    @account.save! if @account&.new_record?
    self.account_id ||= @account&.id
    row = self.class.transaction do |db|
      RelayQueries::Insert.call(
        db,
        account_id: account_id,
        direction: DIRECTIONS.fetch(direction, 0),
        state: STATES.fetch(state, 0),
        inbox_url: inbox_url,
        requires_opt_in: !!requires_opt_in,
        uri: uri,
        follow_activity_id: follow_activity_id,
        created_at: created_at&.floor(6),
        updated_at: updated_at&.floor(6)
      )
    end
    assign_row(row)
    @new_record = false
    @destroyed = false
    true
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.transaction do |db|
      RelayQueries::Update.call(
        db,
        id: id,
        account_id: account_id,
        direction: DIRECTIONS.fetch(direction, 0),
        state: STATES.fetch(state, 0),
        inbox_url: inbox_url,
        requires_opt_in: !!requires_opt_in,
        uri: uri,
        follow_activity_id: follow_activity_id,
        updated_at: updated_at&.floor(6)
      )
    end
    assign_row(row)
    true
  end
end
