# frozen_string_literal: true

# == Schema Information
#
# Table name: account_pins
#
#  id                :bigint(8)        not null, primary key
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint(8)        not null
#  target_account_id :bigint(8)        not null
#
class AccountPin
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  INSERT_LABEL = 'AccountPinQueries::Insert'.freeze
  DELETE_LABEL = 'AccountPinQueries::Delete'.freeze
  DELETE_BY_IDS_LABEL = 'AccountPinQueries::DeleteByIds'.freeze

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :target_account_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :account_id, :target_account_id, presence: true
  validate :validate_follow_relationship

  class Collection
    def initialize(account_id:, target_account_id:)
      @account_id = account_id
      @target_account_id = target_account_id
    end

    def count = exists? ? 1 : 0
    def exists? = !pin.nil?
    def sole = Array(pin).sole

    def create!
      AccountPin.create!(account_id: @account_id, target_account_id: @target_account_id)
    end

    private

    def pin
      AccountPin.find_pair(@account_id, @target_account_id)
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

    def find(id)
      row = read { |db| AccountPinQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountPin with 'id'=#{id.inspect}")
    end

    def find_pair(account_id, target_account_id)
      row = read { |db| AccountPinQueries::FindPair.call(db, account_id:, target_account_id:) }
      from_row(row) if row
    end

    def endorsed_target_ids(account_id, target_account_ids)
      return [] if target_account_ids.empty?

      read { |db| AccountPinQueries::EndorsedTargetIds.call(db, account_id:, target_account_ids:) }
    end

    def visible_endorsements(account_id)
      read { |db| AccountPinQueries::VisibleEndorsements.call(db, account_id:) }.map { |row| endorsed_account_from_row(row) }
    end

    def visible_endorsement_page(account_id, limit:, max_id:, since_id:)
      binds = { account_id:, limit: }
      parts = []
      if max_id.present?
        parts << :before
        binds[:max_id] = max_id.to_i
      end
      if since_id.present?
        parts << :after
        binds[:since_id] = since_id.to_i
      end

      read { |db| AccountPinQueries::VisibleEndorsementPage.variant(*parts).call(db, **binds) }.map { |row| endorsed_account_from_row(row) }
    end

    def endorse!(account, target)
      find_pair(account.id, target.id) || create!(account:, target_account: target)
    end

    def unendorse!(account, target)
      find_pair(account.id, target.id)&.destroy!
    end

    # The enclosing Follow delete owns the transaction and invalidates both
    # directions of the relationship cache after it commits.
    def delete_after_unfollow(db, account_id:, target_account_id:)
      row = AccountPinQueries::FindPair.call(db, account_id:, target_account_id:)
      AccountPinQueries::DeleteByIds.call(db, ids: [row.id]) if row
    end

    # Account deletion owns its cache lifecycle, just like the bulk purge.
    def delete_links_for_account(account_id)
      write(DELETE_BY_IDS_LABEL) do |db|
        ids = AccountPinQueries::TouchingAccountIds.call(db, account_id:)
        AccountPinQueries::DeleteByIds.call(db, ids:) unless ids.empty?
      end
    end

    def reassign_outgoing!(old_account_id, new_account_id)
      reassign!(AccountPinQueries::OutgoingIds, AccountPinQueries::ReassignOwner, old_account_id, new_account_id)
    end

    def reassign_incoming!(old_account_id, new_account_id)
      reassign!(AccountPinQueries::IncomingIds, AccountPinQueries::ReassignTarget, old_account_id, new_account_id)
    end

    def create!(attributes = {})
      new(attributes).save!
    end

    def where(account: nil, target_account: nil, account_id: account&.id, target_account_id: target_account&.id)
      Collection.new(account_id:, target_account_id:)
    end

    def exists?(id)
      !read { |db| AccountPinQueries::Find.call(db, id:) }.nil?
    end

    private

    def endorsed_account_from_row(row)
      Account.instantiate(row.account_attributes).tap do |account|
        account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
        account.preload_user(User.instantiate(row.user_attributes))
      end
    end

    def reassign!(ids_query, update_query, old_account_id, new_account_id)
      ids = read { |db| ids_query.call(db, account_id: old_account_id) }
      ids.each do |id|
        Account.translate_errors do
          Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db|
            update_query.call(db, id:, old_account_id:, new_account_id:, now: Time.current.floor(6))
          end
        end
      rescue Mastodon::Persistence::RecordNotUnique
        # Leave conflicting pins on the duplicate account for its teardown.
        next
      end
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

  def save
    return false unless valid?

    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.now.utc
    row = self.class.write(INSERT_LABEL) do |db|
      AccountPinQueries::Insert.call(db, account_id:, target_account_id:, created_at: now, updated_at: now)
    end
    assign_row(row)
    invalidate_caches!
    self
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| AccountPinQueries::Delete.call(db, id:) }
    @destroyed = true
    invalidate_caches!
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'AccountPin was not destroyed')
  end

  def reload(*)
    row = self.class.read { |db| AccountPinQueries::Find.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountPin with 'id'=#{id.inspect}" unless row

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

  def validate_follow_relationship
    return if account.nil? || target_account.nil?

    errors.add(:base, I18n.t('accounts.pin_errors.following')) unless account.following?(target_account)
  rescue ArgumentError
    errors.add(:base, I18n.t('accounts.pin_errors.following'))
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

  def invalidate_caches!
    Rails.cache.delete(['relationships', account_id, target_account_id])
    Rails.cache.delete(['relationships', target_account_id, account_id])
  end
end
