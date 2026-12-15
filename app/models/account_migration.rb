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
  include ActiveModel::Validations::Callbacks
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

  before_validation :set_target_account, if: -> { acct.present? }
  before_validation :set_followers_count

  validates :acct, presence: true, domain: { acct: true }
  validate :validate_migration_cooldown
  validate :validate_target_account

  class Collection
    def initialize(account)
      @account = account
    end

    def last
      AccountMigration.latest_for_account(@account.id)
    end

    def create!(acct:)
      AccountMigration.record_operator_move!(account: @account, acct:)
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

    def find(id)
      row = read { |db| AccountMigrationQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountMigration with 'id'=#{id.inspect}")
    end

    def history_for_account(account_id)
      rows = read { |db| AccountMigrationQueries::HistoryForAccount.call(db, account_id:) }
      rows.map do |row|
        from_row(row).tap { |migration| migration.target_account = Account.instantiate(row.target_attributes) }
      end
    end

    def latest_for_account(account_id)
      row = read { |db| AccountMigrationQueries::LatestForAccount.call(db, account_id:) }
      from_row(row) if row
    end

    def cooldown_for_account(account_id)
      row = read { |db| AccountMigrationQueries::CooldownForAccount.call(db, account_id:, created_after: cooldown_duration_ago) }
      from_row(row) if row
    end

    def delivery_record(id)
      row = read { |db| AccountMigrationQueries::DeliveryRecord.call(db, id:) }
      return unless row

      from_row(row).tap do |migration|
        migration.account = Account.instantiate(row.source_attributes)
        migration.target_account = Account.instantiate(row.target_attributes)
      end
    end

    def record_operator_move!(account:, acct:)
      migration = new(account:, acct:)
      migration.record_under_lock!
      migration
    end

    def delete_history_for_account(account_id)
      write(DELETE_BY_ACCOUNT_LABEL) { |db| AccountMigrationQueries::DeleteByAccountId.call(db, account_id:) }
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

  def save_with_challenge(current_user)
    if current_user.encrypted_password.present?
      errors.add(:current_password, :invalid) unless current_user.valid_password?(current_password)
    else
      errors.add(:current_username, :invalid) unless account.username == current_username
    end

    return false unless errors.empty?

    record_under_lock!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def record_under_lock!
    # Validation reads the current cooldown while the same source-account
    # lock used by both the settings form and the operator command is held.
    with_redis_lock("account_migration:#{account_id}") { save! }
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
    errors.add(:base, I18n.t('migrations.errors.on_cooldown')) if account_id && self.class.cooldown_for_account(account_id)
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
