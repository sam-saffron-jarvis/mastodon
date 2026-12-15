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

    def for_status(status_id)
      read { |db| StatusGraphQueries::MentionsForStatus.call(db, status_id:) }.map { |row| instantiate(row.to_h) }
    end

    def each_for_account(account_id)
      return enum_for(__method__, account_id) unless block_given?

      query = StatusGraphQueries::MentionsByAccount
      binds = { account_id: account_id, limit: 1000 }
      loop do
        rows = read { |db| query.call(db, **binds) }
        rows.each { |row| yield instantiate(row.to_h) }
        break if rows.size < binds[:limit]

        query = StatusGraphQueries::MentionsByAccount.variant(:after)
        binds[:after_id] = rows.last.id
      end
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

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.silent = false if self[:silent].nil?
    self.created_at ||= now
    self.updated_at = now
    return false if validate && !valid?

    self.class.write do |db|
      owner = status
      author = account
      persist_belongs_to_records!([author, owner])
      self.account_id = author.id if author
      self.status_id = owner.id if owner
      binds = { account_id: account_id, status_id: status_id, silent: silent?,
                created_at: created_at.getutc.floor(6), updated_at: updated_at.getutc.floor(6) }
      row = if new_record?
              StatusGraphQueries::InsertMention.call(db, **binds)
            else
              StatusGraphQueries::UpdateMention.call(db, id: id, **binds.except(:created_at))
            end
      next false unless row

      assign_attributes(row.to_h)
      mark_persisted
      owner&.reset_active_mentions
      true
    end
  rescue PG::Error => e
    translated = StatusGraph::Record::PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
    raise translated, "#{e.class}: #{e.message}" if translated

    raise
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def update(attributes)
    assign_attributes(attributes)
    save
  end

  def update!(attributes)
    assign_attributes(attributes)
    save!
  end

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    save(validate: false)
  end

  def destroy
    return self if destroyed?
    return mark_destroyed unless persisted?

    self.class.write do |db, transaction|
      Notification.for_activity(self)&.destroy!
      StatusGraphQueries::DeleteMention.call(db, id: id)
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
