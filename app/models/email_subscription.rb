# frozen_string_literal: true

# == Schema Information
#
# Table name: email_subscriptions
#
#  id                 :bigint(8)        not null, primary key
#  confirmation_token :string
#  confirmed_at       :datetime
#  email              :string           not null
#  locale             :string           not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  account_id         :bigint(8)        not null
#
# Plain ActiveModel replacement for the retired EmailSubscription AR model.
class EmailSubscription
  include ActiveModel::Model
  include ActiveModel::Attributes
  include GlobalID::Identification
  extend ActiveModel::Naming

  INSERT_LABEL = 'EmailSubscriptionQueries::Insert'.freeze
  CONFIRM_LABEL = 'EmailSubscriptionQueries::Confirm'.freeze
  DELETE_LABEL = 'EmailSubscriptionQueries::Delete'.freeze
  DELETE_BY_IDS_LABEL = 'EmailSubscriptionQueries::DeleteByIds'.freeze
  DELETE_ALL_LABEL = 'EmailSubscriptionQueries::DeleteAll'.freeze

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :confirmation_token, :string
  attribute :confirmed_at, ActiveModel::Type::DateTime.new
  attribute :email, :string
  attribute :locale, :string
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :email, presence: true, email_address: true, length: { maximum: 320 }
  validate :validate_email_uniqueness
  validates :email, email_mx: true, if: :email_changed_for_validation?

  AccountSummary = Data.define(:account, :subscriber_count)
  BATCH_SIZE = 1_000

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      record = new(attributes)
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

    def find(id)
      row = read { |db| EmailSubscriptionQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailSubscription with 'id'=#{id.inspect}")
    end

    def find_for_confirmation!(token)
      row = read { |db| EmailSubscriptionQueries::FindByToken.call(db, confirmation_token: token) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailSubscription")
    end

    def latest!
      row = read { |db| EmailSubscriptionQueries::Latest.call(db) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailSubscription")
    end

    def count_for_account(account_id)
      read { |db| EmailSubscriptionQueries::CountForAccount.call(db, account_id:) }
    end

    def confirmed_count_for(account_id)
      read { |db| EmailSubscriptionQueries::ConfirmedCount.call(db, account_id:) }
    end

    def confirmed_for_account?(account_id)
      read { |db| !EmailSubscriptionQueries::HasConfirmed.call(db, account_id:).nil? }
    end

    def each_confirmed_id(account_id)
      after_id = nil
      loop do
        scope = { account_id:, limit: BATCH_SIZE }
        query = EmailSubscriptionQueries::ConfirmedIds
        ids = read { |db| after_id ? query.variant(:after).call(db, **scope, after_id:) : query.call(db, **scope) }
        ids.each { |id| yield id }
        break if ids.size < BATCH_SIZE

        after_id = ids.last
      end
    end

    def delete_expired_unconfirmed(cutoff)
      after_id = nil
      loop do
        scope = { cutoff:, limit: BATCH_SIZE }
        query = EmailSubscriptionQueries::ExpiredIds
        ids = read { |db| after_id ? query.variant(:after).call(db, **scope, after_id:) : query.call(db, **scope) }
        break if ids.empty?

        write(DELETE_BY_IDS_LABEL) { |db| EmailSubscriptionQueries::DeleteByIds.call(db, ids:, cutoff:) }
        break if ids.size < BATCH_SIZE

        after_id = ids.last
      end
    end

    def purge_all
      last_id = read { |db| EmailSubscriptionQueries::LargestId.call(db) }
      return unless last_id

      loop do
        count = write(DELETE_ALL_LABEL) { |db| EmailSubscriptionQueries::DeleteAll.call(db, last_id:, limit: BATCH_SIZE) }
        break if count < BATCH_SIZE
      end
    end

    def admin_accounts_with_subscribers
      read { |db| EmailSubscriptionQueries::AdminAccountsWithSubscribers.call(db) }.map do |row|
        account = Account.instantiate(row.account_attributes)
        account.preload_user(User.instantiate(row.user_attributes))
        AccountSummary.new(account:, subscriber_count: row.subscriber_count)
      end
    end

    def admin_page_for(account_id, page:)
      limit = Kaminari.config.default_per_page
      offset = ([page.to_i, 1].max - 1) * limit
      count, rows = read do |db|
        count = EmailSubscriptionQueries::CountForAccount.call(db, account_id:)
        entries = offset < count ? EmailSubscriptionQueries::AdminPageForAccount.call(db, account_id:, limit:, offset:) : []
        [count, entries]
      end
      Kaminari.paginate_array(rows.map { |row| from_row(row) }, total_count: count, limit:, offset:)
    end

    def count
      read { |db| EmailSubscriptionQueries::Count.call(db) }
    end

    def create(attributes = {})
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = {})
      record = new(attributes)
      record.save!
      record
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @email_changed = true
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
    @destroyed = false
    @account = nil
    @email_changed = false
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def email=(value)
    normalized = value.is_a?(String) ? value.squish.downcase : value
    @email_changed = true
    self[:email] = normalized
  end

  def locale=(value)
    self[:locale] = value
  end

  def email_changed_for_validation?
    @email_changed == true && !Rails.env.local?
  end

  def confirmed?
    confirmed_at.present?
  end

  def account
    return nil if account_id.nil?

    @account ||= Account.find_by(id: account_id)
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def save
    return false unless valid?

    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.current.floor(6)
    self.confirmation_token = Devise.friendly_token unless confirmed?
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |_db, transaction|
      row = self.class.write(INSERT_LABEL) do |db|
        EmailSubscriptionQueries::Insert.call(
          db, account_id:, confirmation_token:, confirmed_at:, email: email.to_s, locale: locale.to_s,
              created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      mark_persisted!
      transaction.after_commit do
        EmailSubscriptionMailer.with(subscription_id: row.id).confirmation.deliver_later
      end
    end
    self
  end

  def confirm!
    now = Time.current.floor(6)
    row = self.class.write(CONFIRM_LABEL) { |db| EmailSubscriptionQueries::Confirm.call(db, id:, now:) }
    if row
      self.confirmed_at = row.confirmed_at
      self.updated_at = row.updated_at
    else
      reload
    end
    true
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| EmailSubscriptionQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'EmailSubscription was not destroyed')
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

  def mark_persisted!
    @new_record = false
    @email_changed = false
  end

  def validate_email_uniqueness
    return if email.blank? || account_id.nil?

    exists = if new_record?
               self.class.read { |db| EmailSubscriptionQueries::ExistsByAccountAndEmail.call(db, account_id:, email: email.to_s) }
             else
               self.class.read { |db| EmailSubscriptionQueries::ExistsByAccountAndEmailExcept.call(db, account_id:, email: email.to_s, except_id: id.to_i) }
             end
    errors.add(:email, :taken) if exists
  end
end
