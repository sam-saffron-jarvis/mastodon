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
    include Enumerable

    attr_reader :conditions

    def initialize(parts: [], binds: {}, conditions: {}, rows: nil)
      @parts = parts.dup
      @binds = binds.dup
      @conditions = conditions.dup
      @rows = rows
    end

    def where(conditions = nil)
      return self if conditions.nil? || conditions.empty?

      dup_collection.tap { |c| c.send(:apply_conditions, conditions) }
    end

    def order(ordering)
      dup_collection.tap do |c|
        h = ordering.is_a?(Hash) ? ordering : { ordering => :asc }
        raise NotImplementedError, 'multi-column AccountStat order is not supported' unless h.size == 1

        column, direction = h.first
        raise NotImplementedError, "unsupported AccountStat order #{ordering.inspect}" unless column.to_sym == :id

        c.parts << (direction.to_s.downcase == 'desc' ? :by_id_desc : :by_id_asc)
      end
    end

    def limit(value)
      dup_collection.tap do |c|
        c.parts << :limit
        c.binds[:limit] = value.to_i
      end
    end

    def offset(value)
      dup_collection.tap do |c|
        c.parts << :offset
        c.binds[:offset] = value.to_i
      end
    end

    def includes(*) = self
    def preload(*) = self
    def each(&block) = to_a.each(&block)
    def to_a
      @rows ||= self.class.load_rows(@parts, @binds)
    end
    alias to_ary to_a
    alias all to_a
    alias load to_a
    def empty? = to_a.empty?
    def any?(*args, &block) = to_a.any?(*args, &block)
    def size = to_a.size
    alias length size
    def count(*args, &block)
      return to_a.count(*args, &block) if args.any? || block

      @rows = nil
      to_a.size
    end
    def first(*) = to_a.first(*)
    def last = to_a.last
    def find_each(&block) = to_a.each(&block)
    def pluck(*columns) = to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
    def ids = pluck(:id)
    def exists?(*args, &block) = args.empty? && !block ? any? : to_a.any?(*args, &block)

    def find(id)
      cast = Integer(id.to_s, 10)
      record = to_a.find { |r| r.id == cast }
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStat with 'id'=#{id.inspect}"
    rescue ArgumentError, TypeError
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStat with 'id'=#{id.inspect}"
    end

    def find_by(conditions)
      where(conditions).first
    end

    def find_by!(conditions)
      find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStat")
    end

    def destroy_all
      ids = self.ids
      return 0 if ids.empty?

      AccountStat.write { |db| AccountStatQueries::DeleteByIds.call(db, ids: ids) }
      @rows = []
      ids.size
    end
    alias delete_all destroy_all
    def update_all(attributes)
      records = to_a
      records.each { |record| record.update(attributes) }
      records.size
    end
    def touch_all(*names, **attrs)
      names = [:updated_at] if names.empty? && attrs.empty?
      timestamp = Time.current
      update_all(names.each_with_object({}) { |name, out| out[name.to_sym] = timestamp }.merge(attrs))
    end

    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)

    def self.load_rows(parts, binds)
      binds = binds.dup
      rows = AccountStat.read do |db|
        AccountStatQueries::Collection.variant(*parts.uniq).call(db, **binds)
      end
      rows.map { |row| AccountStat.instantiate(row.attributes) }
    end

    protected

    attr_reader :parts, :binds

    private

    def dup_collection
      self.class.new(parts: @parts, binds: @binds, conditions: @conditions, rows: @rows)
    end

    def apply_conditions(conditions)
      conditions.each do |key, value|
        case key.to_sym
        when :account_id
          if value.nil?
            parts << :id_null
          else
            parts << :account_id
            binds[:account_id] = value.to_i
          end
        when :account
          parts << :account_id
          binds[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :id
          if value.nil?
            parts << :id_null
          elsif value.is_a?(Array)
            parts << :ids
            binds[:ids] = value.map(&:to_i)
          else
            parts << :id
            binds[:id] = value.to_i
          end
        when :last_status_at
          if value.nil?
            parts << :last_status_null
          elsif value.is_a?(Range)
            raise NotImplementedError, 'AccountStat bounded last_status_at range is not supported' unless value.begin.nil? && value.end

            parts << :last_status_before
            binds[:cutoff] = value.end
          elsif value.is_a?(Array) && value.include?(nil) && value.any? { |v| v.is_a?(Range) && v.begin.nil? && v.end }
            parts << :without_recent_activity
            binds[:cutoff] = value.find { |v| v.is_a?(Range) }.end
          else
            raise NotImplementedError, 'unsupported AccountStat last_status_at filter'
          end
        else
          raise NotImplementedError, "unsupported AccountStat filter #{key}"
        end
      end
      @conditions.merge!(conditions.transform_keys(&:to_sym))
      @rows = nil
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

    def connection_pool
      return nil if Mastodon::QsqlRuntime.ar_free?

      ActiveRecord::Base.connection_pool if defined?(ActiveRecord::Base) && ActiveRecord::Base.respond_to?(:connection_pool)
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

    def find_by(attributes)
      return nil if attributes.nil?

      attrs = attributes.transform_keys(&:to_sym)
      if attrs.size == 1
        key, value = attrs.first
        case key
        when :account_id
          return nil if value.nil?

          row = read { |db| AccountStatQueries::FindByAccountId.call(db, account_id: value.to_i) }
          return row && instantiate(row.attributes)
        when :id
          return nil if value.nil?

          cast = cast_id(value)
          return nil unless cast

          row = read { |db| AccountStatQueries::Find.call(db, id: cast) }
          return row && instantiate(row.attributes)
        end
      end
      where(attrs).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStat")
    end

    def find_or_create_by(attributes = nil)
      find_by(attributes) || create(attributes)
    end

    def find_or_create_by!(attributes = nil)
      find_by(attributes) || create!(attributes)
    end

    def where(conditions = nil)
      Collection.new.where(conditions)
    end

    def all = Collection.new

    def delete_all
      all.delete_all
    end

    def destroy_all
      all.destroy_all
    end

    def update_all(attributes)
      all.update_all(attributes)
    end

    def count(conditions = nil)
      return where(conditions).count unless conditions.nil?

      read { |db| AccountStatQueries::Count.call(db) }
    end

    def by_recent_status
      Collection.new(parts: [:recent])
    end

    def without_recent_activity
      Collection.new(parts: [:without_recent_activity], binds: { cutoff: 1.month.ago })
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

    def apply_delta(account_id:, key:, delta:, status_created_at: nil)
      query = case key.to_sym
              when :statuses_count then AccountStatQueries::UpsertStatusesCount
              when :following_count then AccountStatQueries::UpsertFollowingCount
              when :followers_count then AccountStatQueries::UpsertFollowersCount
              else raise ArgumentError, "Invalid key #{key}"
              end
      binds = { account_id: account_id, delta: delta.to_i }
      binds[:status_created_at] = (status_created_at || Time.now.utc) if key.to_sym == :statuses_count
      row = write { |db| query.call(db, **binds) }
      instantiate(row.to_h.transform_keys(&:to_s))
    end

    def upsert(values, on_duplicate: nil, unique_by: nil)
      attrs = values.transform_keys(&:to_sym)
      key = (attrs.keys & %i[statuses_count following_count followers_count]).first
      raise NotImplementedError, 'unsupported AccountStat upsert' unless key && attrs[:account_id]

      apply_delta(account_id: attrs[:account_id], key: key, delta: attrs[key], status_created_at: attrs[:last_status_at])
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

  def init_with_attributes(attributes)
    attributes.each { |key, value| self[key] = value if COLUMN_NAMES.include?(key.to_s) }
    @new_record = false
    @destroyed = false
    @original_attributes = current_attributes
    @saved_changes = {}
    self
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
    return self if new_record?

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
