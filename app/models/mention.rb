# frozen_string_literal: true

# == Schema Information
#
# Table name: mentions
#
#  id         :bigint(8)        not null, primary key
#  silent     :boolean          default(FALSE), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#  status_id  :bigint(8)        not null
#
class Mention
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new

  attribute :id, I
  attribute :account_id, I
  attribute :status_id, I
  attribute :silent, B, default: false
  attribute :created_at, T
  attribute :updated_at, T

  validates :account, :status, presence: true
  validate :validate_uniqueness

  def initialize(attributes = nil, account: nil, status: nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    account ||= attrs.delete('account')
    status ||= attrs.delete('status')
    attrs['account_id'] ||= account.id if account&.id
    attrs['status_id'] ||= status.id if status&.id
    @account = account if account
    @status = status if status
    super(attrs)
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  def status=(record)
    @status = record
    self.status_id = record&.id
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountMentions.call(db) }
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindMention.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Mention with 'id'=#{id.inspect}"
    end

    def for_status(status_id)
      read { |db| StatusGraphQueries::MentionsForStatus.call(db, status_id:) }.map { |row| instantiate(row.to_h) }
    end

    def latest
      row = read { |db| StatusGraphQueries::LatestMention.call(db) }
      instantiate(row.to_h) if row
    end
  end

  def account
    return @account if defined?(@account) && matches_foreign_key?(@account, :account_id)

    @account = account_id && Account.find_by(id: account_id)
  end

  def preload_account(record)
    @account = record
    self
  end

  def status
    return @status if defined?(@status) && matches_foreign_key?(@status, :status_id)

    @status = status_id && Status.find_by(id: status_id)
  end

  def preload_status(record)
    @status = record
    self
  end

  def silent?
    !!self[:silent]
  end

  def active?
    !silent?
  end

  def username
    account&.username
  end

  def acct
    account&.acct
  end

  def save(db: nil)
    return false if destroyed?

    now = Time.now.utc
    self.silent = false if self[:silent].nil?
    self.created_at ||= now
    self.updated_at = now
    return false unless valid?

    row = if db
            write_row(db, now)
          else
            self.class.write { |connection| write_row(connection, now) }
          end
    return false unless row

    assign_attributes(row.to_h)
    mark_persisted
    @status&.reset_active_mentions
    true
  rescue PG::Error => e
    Mastodon::Persistence.raise_pg_error(e)
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def destroy
    return self if destroyed?
    return mark_destroyed unless persisted?

    self.class.write do |db, transaction|
      next unless StatusGraphQueries::DeleteMention.call(db, id:, account_id:, status_id:)

      Notifications.remove_activity(self)
      @status&.reset_active_mentions
      mark_destroyed
      transaction.after_rollback do
        @destroyed = false
        @status&.reset_active_mentions
      end
    end
    self
  end

  private

  def write_row(db, now)
    if new_record?
      author = account
      owner = status
      persist_belongs_to_records!([author, owner])
      self.account_id = author.id
      self.status_id = owner.id
      StatusGraphQueries::InsertMention.call(db, account_id:, status_id:, silent: silent?,
                                            created_at: created_at.getutc.floor(6), updated_at: now.floor(6))
    else
      StatusGraphQueries::SetMentionSilence.call(db, id:, account_id:, status_id:, silent: silent?, updated_at: now.floor(6))
    end
  end

  def reset_association_caches_for_reload
    remove_instance_variable(:@account) if defined?(@account)
    remove_instance_variable(:@status) if defined?(@status)
  end

  def validate_uniqueness
    return unless account_id && status_id

    exists = self.class.read do |db|
      StatusGraphQueries::MentionExists.call(db, account_id: account_id, status_id: status_id, exclude_id: id || 0)
    end
    errors.add(:account_id, :taken) if exists
  end
end
