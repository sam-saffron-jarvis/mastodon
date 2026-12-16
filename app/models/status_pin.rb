# frozen_string_literal: true

# == Schema Information
#
# Table name: status_pins
#
#  id         :bigint(8)        not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#  status_id  :bigint(8)        not null
#
class StatusPin
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :account_id, I
  attribute :status_id, I
  attribute :created_at, T
  attribute :updated_at, T

  validates_with StatusPinValidator

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  def preload_account(record)
    @account = record
    self
  end

  def status
    return @status if defined?(@status)

    @status = status_id && Status.find_by(id: status_id)
  end

  def status=(record)
    @status = record
    self.status_id = record&.id
  end

  def preload_status(record)
    @status = record
    self
  end

  class << self
    def count
      read { |db| StatusPins::Queries::CountStatusPins.call(db) }
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusPins::Queries::FindStatusPin.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find StatusPin with 'id'=#{id.inspect}"
    end

    def create(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save!
      record
    end

    def for_pair(account_id:, status_id:)
      return unless account_id && status_id

      row = read { |db| StatusPins::Queries::StatusPinPair.call(db, account_id:, status_id:) }
      instantiate(row.to_h) if row
    end

    def for_status(status_id)
      return unless status_id

      row = read { |db| StatusPins::Queries::StatusPinByStatus.call(db, status_id:) }
      instantiate(row.to_h) if row
    end

    def exists?(account:, status:)
      return false unless account&.id && status&.id

      read { |db| NativeTimelineRelationshipQueries::RenderPinned.call(db, viewer_id: account.id, status_id: status.id) }
    end

    def count_for_account(account_id)
      read { |db| StatusPins::Queries::CountForAccount.call(db, account_id:) }
    end

    def status_ids(account_id)
      read { |db| StatusPins::Queries::StatusPinIdsByAccount.call(db, account_id:) }
    end

    def pinned_statuses(account)
      return [] unless account.persisted?

      rows = read { |db| StatusPins::Queries::PinnedStatusesForAccount.call(db, account_id: account.id) }
      rows.map do |row|
        status = Status.instantiate(row.to_h)
        status.preload_account(account) if status.account_id == account.id
        status
      end
    end

    def delete_for_account(account_id)
      write { |db| StatusPins::Queries::DeleteForAccount.call(db, account_id:) }
    end
  end

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    self.class.write do |db|
      persist_belongs_to_records!([@account, @status])
      self.account_id = @account.id if @account&.id
      self.status_id = @status.id if @status&.id
      next false if validate && !valid_with_locked_status?(db)

      row = if new_record?
              StatusPins::Queries::InsertStatusPin.call(db, account_id: account_id, status_id: status_id, created_at: created_at.getutc.floor(6), updated_at: updated_at.getutc.floor(6))
            else
              StatusPins::Queries::UpdateStatusPin.call(db, id: id, account_id: account_id, status_id: status_id, updated_at: updated_at.getutc.floor(6))
            end
      next false unless row

      assign_attributes(row.to_h)
      mark_persisted
      true
    end
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def destroy
    if persisted?
      self.class.write { |db| StatusPins::Queries::DeleteStatusPin.call(db, id: id) }
      invalidate_cleanup_info
    end
    mark_destroyed
    self
  end

  alias destroy! destroy

  private

  def valid_with_locked_status?(db)
    unless account
      errors.add(:account, :required)
      return false
    end

    # Serialize local pin-limit checks for the owner across different posts.
    AccountPersistence::Queries::LockAccount.call(db, id: account_id) if account_local?
    row = StatusGraphQueries::LockStatus.call(db, id: status_id) if status_id
    if row.nil? || row.deleted_at
      errors.add(:status, :required)
      return false
    end

    preload_status(Status.instantiate(row.to_h))
    valid?
  end

  def invalidate_cleanup_info
    return unless account_matches_status_account? && account_local?

    account.statuses_cleanup_policy&.invalidate_last_inspected(status, :unpin)
  end

  def account_matches_status_account?
    account_id == status&.account_id
  end

  def account_local?
    !!account&.local?
  end
end
