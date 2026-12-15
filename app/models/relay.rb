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

    def admin_listing
      preload_accounts(read { |db| RelayQueries::AdminList.call(db) }.map { |row| from_row(row) })
    end

    def enabled_opt_in
      read { |db| RelayQueries::OptInOptions.call(db) }.map { |row| from_row(row) }
    end

    def opt_in_settings_relays
      preload_accounts(enabled_opt_in)
    end

    def opt_in_available?
      read { |db| RelayQueries::HasOptInOptions.call(db) }
    end

    def delivery_inboxes(account_id)
      read { |db| RelayQueries::DeliveryInboxes.call(db, account_id:) }
    end

    def forwarding_actor?(account_id)
      read { |db| RelayQueries::ForwardingActor.call(db, account_id:) }
    end

    def for_actor(account_id)
      row = read { |db| RelayQueries::FindByAccount.call(db, account_id:) }
      from_row(row) if row
    end

    def for_follow_activity(activity_id)
      row = read { |db| RelayQueries::FindByFollowActivityId.call(db, follow_activity_id: activity_id) }
      from_row(row) if row
    end

    def lookup(raw_id)
      id = cast_id(raw_id)
      return unless id && ID_RANGE.cover?(id)

      row = read { |db| RelayQueries::Find.call(db, id:) }
      from_row(row) if row
    end

    def find(id)
      raw = id.respond_to?(:id) ? id.id : id
      lookup(raw) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Relay with 'id'=#{raw.inspect}")
    end

    def count
      read { |db| RelayQueries::Count.call(db) }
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

    private

    def preload_accounts(relays)
      accounts = Account.by_ids(relays.filter_map(&:account_id).uniq).index_by(&:id)
      relays.each { |relay| relay.send(:assign_account, accounts[relay.account_id]) }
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
