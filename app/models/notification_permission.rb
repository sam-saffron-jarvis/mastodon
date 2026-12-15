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

  CLEANUP_BATCH_SIZE = 1_000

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

    def allowed?(account_id, from_account_id)
      read { |db| !NotificationPermissionQueries::Exists.call(db, account_id:, from_account_id:).nil? }
    end

    def revoke_from_sender(account_id, from_account_id)
      revoke_in_batches(NotificationPermissionQueries::IdsFromSender, account_id:, from_account_id:)
    end

    def destroy_for_account(account_id)
      revoke_in_batches(NotificationPermissionQueries::OwnedIds, account_id:)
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

    def read(&block)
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

    def revoke_in_batches(query, **scope)
      after_id = nil
      loop do
        statement = after_id ? query.variant(:after) : query
        binds = after_id ? scope.merge(after_id:) : scope
        ids = read { |db| statement.call(db, **binds, limit: CLEANUP_BATCH_SIZE) }
        ids.each { |id| transaction { |db| NotificationPermissionQueries::DeleteById.call(db, id:) } }
        break if ids.size < CLEANUP_BATCH_SIZE

        after_id = ids.last
      end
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
end
