# frozen_string_literal: true

class Block
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  COLUMN_NAMES = %w(id uri created_at updated_at account_id target_account_id).freeze

  attribute :id, :integer, limit: 8
  attribute :uri, :string
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :account_id, :integer, limit: 8
  attribute :target_account_id, :integer, limit: 8

  Queries = Relationships::Blocks::Queries
  private_constant :Queries

  class << self
    def table_name = 'blocks'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Block')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def outgoing(account_id)
      read { |db| Queries::Outgoing.call(db, account_id:) }.map { |row| instantiate(row.to_h) }
    end

    def incoming(target_account_id)
      read { |db| Queries::Incoming.call(db, target_account_id:) }.map { |row| instantiate(row.to_h) }
    end

    def local_blockers(target_account_id)
      read { |db| Queries::LocalBlockers.call(db, target_account_id:) }.map { |row| instantiate(row.to_h) }
    end

    def blocked_ids(account_id, candidates = nil)
      return read { |db| Queries::AllTargets.call(db, account_id:) } if candidates.nil?

      ids = candidates.compact.uniq
      return [] if ids.empty?

      read { |db| Queries::Targets.call(db, account_id:, ids:) }
    end

    def blocker_ids(target_account_id, candidates)
      ids = candidates.compact.uniq
      return [] if ids.empty?

      read { |db| Queries::Sources.call(db, target_account_id:, ids:) }
    end

    def excluded_ids(account_id)
      read { |db| Queries::Excluded.call(db, account_id:) }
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

    def pair(account_id, target_account_id)
      read { |db| Queries::ExistsPair.call(db, account_id: account_id, target_account_id: target_account_id) }
    end
  end

  validates :account, presence: { message: :required }
  validates :target_account, presence: { message: :required }
  validate :validate_uniqueness

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    assign_attributes(attributes) if attributes
    @original_attributes = current_attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    attributes.each { |k, v| self[k] = v if COLUMN_NAMES.include?(k) }
    @original_attributes = current_attributes
    self
  end
  private :init_from_row

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end
  def current_attributes = COLUMN_NAMES.index_with { |n| self[n] }
  def attributes = current_attributes
  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) { |(k, v), out| out[k] = [baseline[k], v] unless baseline[k] == v }
  end
  def changed? = changes.any?
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def new_record? = @new_record

  def ==(other)
    return true if equal?(other)

    other.instance_of?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [self.class, id].hash
  end
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false
  def has_changes_to_save? = changed?
  def previously_new_record? = @previously_new_record || false

  def validate_uniqueness
    return if account_id.blank? || target_account_id.blank?

    existing = self.class.read { |db| Queries::ByPair.call(db, account_id:, target_account_id:) }
    errors.add(:account_id, :taken) if existing && (new_record? || existing.id != id)
  end

  def set_uri
    self.uri = ActivityPub::TagManager.instance.generate_uri_for(self) if uri.nil?
  end

  def local? = false

  def account
    assigned = assigned_association(:account)
    return assigned if assigned && assigned.id == account_id

    Account.find_by(id: account_id) if account_id
  end

  def target_account
    assigned = assigned_association(:target_account)
    return assigned if assigned && assigned.id == target_account_id

    Account.find_by(id: target_account_id) if target_account_id
  end

  def account=(value)
    remember_association(:account, value)
    self.account_id = value&.id
  end

  def target_account=(value)
    remember_association(:target_account, value)
    self.target_account_id = value&.id
  end

  def save(**options)
    persist_assigned_association(:account, :account_id)
    persist_assigned_association(:target_account, :target_account_id)
    set_uri if new_record? && uri.nil?
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys
      row = self.class.write do |db|
        id.present? ? Queries::InsertWithId.call(db, **binds) : Queries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
      @previously_new_record = true
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| Queries::UpdateAll.call(db, **attributes.symbolize_keys.except(:created_at)) }
      self.updated_at = row&.updated_at || updated_at
      @previously_new_record = false
    end
    @original_attributes = current_attributes
    self.class.current_transaction.after_commit { invalidate_caches }
    true
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update(attrs = {})
    assign_attributes(attrs)
    save
  end

  def update!(attrs = {})
    assign_attributes(attrs)
    save!
  end

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    save
  end

  def touch(*names)
    now = Time.now.utc
    attrs = {}
    names.each { |n| attrs[n] = now if has_attribute?(n) }
    attrs[:updated_at] = now
    update!(attrs)
  end

  def destroy
    return self if destroyed?

    affected = self.class.write { |db| Queries::Delete.call(db, id:) } if persisted?
    if affected&.positive?
      transaction = self.class.current_transaction
      mark_destroyed!(transaction)
      transaction.after_commit { invalidate_caches }
    else
      @destroyed = true
    end
    self
  end
  alias destroy! destroy

  def mark_destroyed!(transaction)
    @destroyed = true
    transaction.after_rollback { @destroyed = false }
  end

  def delete
    self.class.write { |db| Queries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end

  def invalidate_caches
    Rails.cache.delete(['relationships', account_id, target_account_id])
    Rails.cache.delete(['relationships', target_account_id, account_id])
    Rails.cache.delete("exclude_account_ids_for:#{account_id}")
    Rails.cache.delete("exclude_account_ids_for:#{target_account_id}")
    Rails.cache.delete("follow_recommendations/#{account_id}")
  end
end
