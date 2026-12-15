# frozen_string_literal: true

class AccountStat
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  COLUMN_NAMES = %w(id account_id followers_count following_count statuses_count last_status_at created_at updated_at).freeze

  class PreloadedAssociation
    attr_reader :name

    def initialize(name)
      @name = name
      @loaded = false
      @target = nil
    end

    def target = @target
    def target=(value)
      @loaded = true
      @target = value
    end
    def loaded? = @loaded
    def loaded! = @loaded = true
    def set_inverse_instance(record) = record
    def set_strict_loading(record) = record
    def klass = nil
    def reflection = nil
    def mark_unloaded
      @loaded = false
      @target = nil
    end
  end

  class AttributeBuilder
    def build_from_database(values)
      values.transform_keys(&:to_s)
    end
  end

  class Collection
    def initialize(conditions)
      @conditions = conditions.symbolize_keys
      return if @conditions.size == 1 && %i(id account_id).include?(@conditions.keys.first)

      raise ArgumentError, 'Specify one ID selection for account stats'
    end

    def delete_all
      ids = records.map(&:id)
      return 0 if ids.empty?

      AccountStat.write { |db| AccountStatQueries::DeleteByIds.call(db, ids:) }
    end

    def update_all(attributes)
      rows = records
      rows.each { |stat| stat.update(attributes) }
      rows.size
    end

    private

    def records
      if @conditions.key?(:account_id)
        AccountStat.for_accounts(Array(@conditions[:account_id]))
      else
        ids = Array(@conditions[:id]).filter_map { |id| Account.cast_id(id) }
        return [] if ids.empty?

        AccountStat.read { |db| AccountStatQueries::ForStatIds.call(db, ids:) }.map { |row| AccountStat.instantiate(row.attributes) }
      end
    end
  end

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :followers_count, :integer, limit: 8, default: 0
  attribute :following_count, :integer, limit: 8, default: 0
  attribute :statuses_count, :integer, limit: 8, default: 0
  attribute :last_status_at, :datetime
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  class << self
    def table_name = 'account_stats'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'AccountStat')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'
    def record_timestamps = true
    def attributes_builder
      @attributes_builder ||= AttributeBuilder.new
    end

    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def scope_attributes? = false

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def find(id)
      cast = cast_id(id)
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStat with 'id'=#{id.inspect}" unless cast

      row = read { |db| AccountStatQueries::Find.call(db, id: cast) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStat with 'id'=#{id.inspect}"
    end

    def for_account(account_id)
      id = Account.cast_id(account_id)
      return unless id

      row = read { |db| AccountStatQueries::FindByAccountId.call(db, account_id: id) }
      instantiate(row.attributes) if row
    end

    def for_accounts(account_ids)
      ids = account_ids.filter_map { |id| Account.cast_id(id) }
      return [] if ids.empty?

      read { |db| AccountStatQueries::ForAccountIds.call(db, account_ids: ids) }.map { |row| instantiate(row.attributes) }
    end

    def preload_for_accounts(accounts)
      unloaded = accounts.reject { |account| account.association_cached?(:account_stat) }
      stats = for_accounts(unloaded.filter_map(&:id).uniq).index_by(&:account_id)
      unloaded.each { |account| account.preload_account_stat(stats[account.id]) }
      accounts
    end

    def reassign_account!(old_account_id, new_account_id)
      Account.translate_errors do
        Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db|
          AccountStatQueries::ReassignAccount.call(db, old_account_id:, new_account_id:, now: Time.current.floor(6))
        end
      end
    rescue Mastodon::Persistence::RecordNotUnique
      # Keep the survivor's counters if both accounts already have a row.
      nil
    end

    def find_by(attributes)
      return if attributes.nil?

      attrs = attributes.symbolize_keys
      case attrs.keys
      when [:account_id]
        for_account(attrs[:account_id])
      when [:id]
        id = cast_id(attrs[:id])
        row = read { |db| AccountStatQueries::Find.call(db, id:) } if id
        instantiate(row.attributes) if row
      else
        raise ArgumentError, 'Specify the stat ID or account ID'
      end
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStat")
    end

    def find_or_create_by!(attributes)
      find_by(attributes) || create!(attributes)
    end

    def where(conditions)
      Collection.new(conditions)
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

    def apply_delta(account_id:, key:, delta:, status_created_at: nil, snapshot: nil)
      query = case key
              when :statuses_count then AccountStatQueries::UpsertStatusesCount
              when :following_count then AccountStatQueries::UpsertFollowingCount
              when :followers_count then AccountStatQueries::UpsertFollowersCount
              else raise ArgumentError, "Invalid key #{key}"
              end
      binds = { account_id: account_id, delta: delta.to_i }
      if key == :statuses_count
        now = Time.now.utc
        binds[:status_created_at] = status_created_at && status_created_at < now ? status_created_at : now
      end
      row = write { |db| query.call(db, **binds) }
      snapshot ? snapshot.refresh_counters(row) : instantiate(row)
    end

    private

    def cast_id(value)
      return value if value.is_a?(Integer)
      return nil if value.nil?

      Integer(value.to_s, 10)
    rescue ArgumentError, TypeError
      nil
    end
  end

  validates :account_id, presence: true

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @preloaded = {}
    @saved_changes = {}
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    @preloaded = {}
    @saved_changes = {}
    attributes.each { |key, value| self[key] = value if COLUMN_NAMES.include?(key) }
    @original_attributes = current_attributes
    self
  end
  private :init_from_row

  # All three upserts RETURN the complete row. Refresh the object the caller
  # already holds without a second SELECT (or a second view of concurrent data).
  def refresh_counters(row)
    transaction = ApplicationRecord.current_transaction
    if transaction.open?
      prior = [@attributes, @original_attributes, @new_record, @destroyed, @preloaded]
      generation = @counter_generation || 0
      @counter_generation = generation + 1
      transaction.after_rollback do
        # A discarded savepoint restores its own baseline; if several writes
        # roll back together only the earliest snapshot should survive.
        next if generation >= @counter_generation

        @attributes, @original_attributes, @new_record, @destroyed, @preloaded = prior
        @counter_generation = generation
      end
    end
    init_from_row(row.to_h.stringify_keys)
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end

  def current_attributes
    COLUMN_NAMES.index_with { |name| self[name] }
  end

  def attributes
    current_attributes
  end

  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def new_record? = @new_record
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false

  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) { |(k, v), out| out[k] = [baseline[k], v] unless baseline[k] == v }
  end

  def changed? = changes.any?
  def has_changes_to_save? = changed?
  def changed_attribute_names_to_save
    changes.keys.map(&:to_sym)
  end

  def association(name)
    raise ArgumentError, "unsupported AccountStat association #{name}" unless name.to_sym == :account

    @preloaded ||= {}
    @preloaded[:account] ||= PreloadedAssociation.new(:account)
  end

  def account
    assoc = association(:account)
    return assoc.target if assoc.loaded?

    record = account_id ? Account.find_by(id: account_id) : nil
    assoc.target = record
    record
  end

  def account=(record)
    remember_association(:account, record)
    self.account_id = record&.id
    association(:account).target = record
  end

  def following_count
    [self[:following_count].to_i, 0].max
  end

  def followers_count
    [self[:followers_count].to_i, 0].max
  end

  def statuses_count
    [self[:statuses_count].to_i, 0].max
  end

  def save(**options)
    persist_assigned_association(:account, :account_id)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    @new_record ? insert_record : update_record
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    assign_attributes(attributes)
    save!
  end

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    save(validate: false)
  end

  def reload
    # The counter upsert can assign an ID to a previously empty snapshot.
    return self if id.nil?

    row = self.class.read { |db| AccountStatQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStat with 'id'=#{id.inspect}" unless row

    @preloaded = {}
    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    self
  end

  def destroy
    return false if @destroyed

    self.class.write { |db| AccountStatQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  alias destroy! destroy

  def ==(other)
    other.instance_of?(self.class) && id.present? && other.id == id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [self.class, id].hash
  end

  private

  def insert_record
    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= Time.current.floor(6)
    binds = insert_binds
    row = self.class.write do |db|
      if id.present?
        AccountStatQueries::InsertWithId.call(db, **binds.merge(id: id))
      else
        AccountStatQueries::Insert.call(db, **binds)
      end
    end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @original_attributes = current_attributes
    @new_record = false
    @destroyed = false
    true
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      AccountStatQueries::UpdateAll.call(
        db,
        account_id: account_id,
        followers_count: self[:followers_count].to_i,
        following_count: self[:following_count].to_i,
        last_status_at: last_status_at,
        statuses_count: self[:statuses_count].to_i,
        updated_at: updated_at,
        id: id
      )
    end
    self.updated_at = row&.updated_at || updated_at
    @original_attributes = current_attributes
    @new_record = false
    true
  end

  def insert_binds
    {
      account_id: account_id,
      followers_count: self[:followers_count].to_i,
      following_count: self[:following_count].to_i,
      last_status_at: last_status_at,
      statuses_count: self[:statuses_count].to_i,
      created_at: created_at,
      updated_at: updated_at,
    }
  end
end
