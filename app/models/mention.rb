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

  validate :validate_uniqueness

  def initialize(attributes = nil, account: nil, status: nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    attrs['account_id'] ||= attrs.delete('account')&.id if attrs.key?('account')
    attrs['status_id'] ||= attrs.delete('status')&.id if attrs.key?('status')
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

    def native_quote_access_available? = false

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:account_id]
        return read { |db| StatusGraphQueries::MentionsByAccount.call(db, account_id: attrs[:account_id]) }
          .map { |row| instantiate(row.to_h.stringify_keys) }
      end
      if attrs.keys == [:status_id]
        return read { |db| StatusGraphQueries::MentionsForStatus.call(db, status_id: attrs[:status_id]) }
          .map { |row| instantiate(row.to_h.stringify_keys) }
      end
      raise ArgumentError, "Unsupported Mention condition: #{attributes.inspect}"
    end
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def preload_account(record)
    @account = record
    self
  end

  def status
    return @status if defined?(@status)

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

    persist_belongs_to_records!([@account, @status])
    self.account_id = @account.id if @account&.id
    self.status_id = @status.id if @status&.id
    binds = { account_id: account_id, status_id: status_id, silent: silent? || false,
              created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6) }
    row = if new_record?
            self.class.write { |db| StatusGraphQueries::InsertMention.call(db, **binds) }
          else
            self.class.write { |db| StatusGraphQueries::UpdateMention.call(db, id: id, **binds.except(:created_at)) }
          end
    row&.to_h&.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    mark_persisted
    true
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

  def destroy
    self.class.write { |db| StatusGraphQueries::DeleteMention.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  private

  def validate_uniqueness
    return unless account_id && status_id

    exists = self.class.read do |db|
      StatusGraphQueries::MentionExists.call(db, account_id: account_id, status_id: status_id, exclude_id: id || 0)
    end
    errors.add(:account_id, :taken) if exists
  end
end
