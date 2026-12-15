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

  class BatchEnumerator
    def initialize(collection)
      @collection = collection
    end

    def delete_all
      records = @collection.to_a
      return 0 if records.empty?

      EmailSubscription.write(EmailSubscription::DELETE_BY_IDS_LABEL) do |db|
        EmailSubscriptionQueries::DeleteByIds.call(db, ids: records.map(&:id))
      end
      records.each { |r| r.send(:mark_destroyed!) }
      records.size
    end

    def each(&block)
      @collection.to_a.each(&block)
    end
  end

  class Collection
    include Enumerable

    def initialize(parts: [], binds: {}, order_part: nil, limit_value: nil, offset_value: nil)
      @parts = parts.dup
      @binds = binds.dup
      @order_part = order_part
      @limit_value = limit_value
      @offset_value = offset_value
    end

    def where(conditions = {})
      attrs = conditions.to_h.symbolize_keys
      dup_collection.tap do |c|
        attrs.each do |key, value|
          case key
          when :id
            if value.is_a?(Array)
              c.parts << :ids
              c.binds[:ids] = value.map(&:to_i)
            else
              c.parts << :id
              c.binds[:id] = value.to_i
            end
          when :ids
            c.parts << :ids
            c.binds[:ids] = Array(value).map(&:to_i)
          when :account_id
            c.parts << :account_id
            c.binds[:account_id] = value.to_i
          when :account_ids
            c.parts << :account_ids
            c.binds[:account_ids] = Array(value).map(&:to_i)
          when :account
            c.parts << :account_id
            c.binds[:account_id] = value.id.to_i
          when :confirmation_token
            c.parts << :token
            c.binds[:confirmation_token] = value.to_s
          when :confirmed_at
            c.parts << (value.nil? ? :unconfirmed : :confirmed)
          when :created_at
            apply_time_range(c, value)
          else
            raise ArgumentError, "unsupported EmailSubscription condition #{key.inspect}"
          end
        end
      end
    end

    def confirmed
      dup_collection.tap { |c| c.parts << :confirmed }
    end

    def unconfirmed
      dup_collection.tap { |c| c.parts << :unconfirmed }
    end

    def order(ordering = {})
      key, dir = ordering.is_a?(Hash) ? ordering.first : [ordering, :asc]
      part = key.to_sym == :id && dir.to_s == 'desc' ? :order_id_desc : :order_id_asc
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, part) }
    end

    def limit(value)
      dup_collection.tap { |c| c.instance_variable_set(:@limit_value, value.to_i) }
    end

    def offset(value)
      dup_collection.tap { |c| c.instance_variable_set(:@offset_value, value.to_i) }
    end

    def page(number = 1, per: Kaminari.config.default_per_page)
      Kaminari.paginate_array(to_a, total_count: to_a.size).page(number).per(per)
    end

    def create!(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      attrs[:account_id] ||= @binds[:account_id] if @binds[:account_id]
      record = EmailSubscription.new(attrs)
      record.save!
      record
    end

    def create(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      attrs[:account_id] ||= @binds[:account_id] if @binds[:account_id]
      record = EmailSubscription.new(attrs)
      record.save
      record
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size.to_i) { |batch| yield batch }
    end

    def in_batches(of: 1000)
      BatchEnumerator.new(self)
    end

    def delete_all
      if @parts == [:ids]
        EmailSubscription.write(EmailSubscription::DELETE_BY_IDS_LABEL) do |db|
          EmailSubscriptionQueries::DeleteByIds.call(db, ids: @binds[:ids])
        end
      else
        to_a.each(&:destroy)
      end
    end

    def find(id)
      record = EmailSubscription.find(id)
      matches = @parts.empty? || matches_conditions?(record)
      matches ? record : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailSubscription with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailSubscription")
    end

    def exists? = !to_a.empty?

    def count(*args, &block)
      args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    end
    alias async_count count

    def to_a
      parts = @parts.dup
      binds = @binds.dup
      parts << @order_part if @order_part
      parts << :limit if @limit_value
      binds[:limit] = @limit_value if @limit_value
      parts << :offset if @offset_value
      binds[:offset] = @offset_value if @offset_value
      rows = EmailSubscription.read { |db| EmailSubscriptionQueries::Collection.variant(*parts.uniq).call(db, **binds) }
      rows.map { |row| EmailSubscription.from_row(row) }
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def size = to_a.size
    alias length size
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def pluck(*columns) = to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }

    protected

    attr_reader :parts, :binds, :order_part, :limit_value, :offset_value

    private

    def dup_collection
      Collection.new(parts: @parts, binds: @binds, order_part: @order_part, limit_value: @limit_value, offset_value: @offset_value)
    end

    def apply_time_range(collection, value)
      raise ArgumentError, "unsupported EmailSubscription created_at #{value.inspect}" unless value.is_a?(Range)

      if value.begin
        collection.parts << :created_at_gte
        collection.binds[:created_after] = value.begin
      end
      if value.end
        collection.parts << (value.exclude_end? ? :created_at_lt : :created_at_lte)
        collection.binds[:created_before] = value.end
      end
    end

    def matches_conditions?(record)
      @parts.all? do |part|
        case part
        when :id then record.id == @binds[:id]
        when :account_id then record.account_id == @binds[:account_id]
        when :confirmed then !record.confirmed_at.nil?
        when :unconfirmed then record.confirmed_at.nil?
        when :token then record.confirmation_token == @binds[:confirmation_token]
        else true
        end
      end
    end
  end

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

    def all
      Collection.new
    end

    def confirmed
      Collection.new.confirmed
    end

    def unconfirmed
      Collection.new.unconfirmed
    end

    def where(conditions = {})
      Collection.new.where(conditions)
    end

    def order(ordering = {})
      Collection.new.order(ordering)
    end

    def in_batches(of: 1000)
      unless block_given?
        return BatchEnumerator.new(Collection.new)
      end

      all.in_batches(of: of)
    end

    def find(id)
      row = read { |db| EmailSubscriptionQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailSubscription with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:confirmation_token]
        row = read { |db| EmailSubscriptionQueries::FindByToken.call(db, confirmation_token: attrs[:confirmation_token].to_s) }
        return row ? from_row(row) : nil
      end
      where(attrs).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailSubscription")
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

  def mark_destroyed!
    @destroyed = true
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
