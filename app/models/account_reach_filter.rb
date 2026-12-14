# frozen_string_literal: true

class AccountReachFilter
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations
  include Redisable
  include Lockable

  TARGET_FALSE_POSITIVE_RATE = 0.0001
  TARGET_SATURATION_FALSE_POSITIVE_RATE = 0.75
  BLOOM_FILTER_TARGET_CAPACITIES = [50, 100, 350, 1_000, 1_500, 5_000].freeze
  BATCH_SIZE = 500
  DEBOUNCE_DELAY = 5.minutes

  COLUMN_NAMES = %w(id account_id bloom_filter salt saturated created_at updated_at).freeze

  class ByteaType < ActiveModel::Type::Value
    def cast(value)
      return nil if value.nil?
      return value unless value.is_a?(String)

      if value.start_with?("\\x")
        [value[2..]].pack('H*')
      else
        value
      end
    end
  end

  class BloomFilterSerializer
    def self.load(value)
      return [] if value.nil?

      value = MessagePack.unpack(value)
      value = [value] unless value.first.is_a?(Array)

      value.map do |marshal|
        BloomFit.allocate.tap { |bf| bf.marshal_load(marshal) }
      end
    end

    def self.dump(value)
      return nil if value.empty?

      MessagePack.pack(value.map(&:marshal_dump))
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

    def not(conditions = nil)
      dup_collection.tap { |c| c.send(:apply_negated_conditions, conditions || {}) }
    end

    def includes(*) = self
    def preload(*) = self
    def limit(value)
      dup_collection.tap { |c| c.parts << :limit; c.binds[:limit] = value.to_i }
    end
    def offset(value)
      dup_collection.tap { |c| c.parts << :offset; c.binds[:offset] = value.to_i }
    end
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
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*) = to_a.first(*)
    def last = to_a.last
    def find_each(&block) = to_a.each(&block)
    def pluck(*columns) = to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
    def pick(*columns) = pluck(*columns).first
    def ids = pluck(:id)
    def exists?(*args, &block) = args.empty? && !block ? any? : to_a.any?(*args, &block)
    def find(id)
      cast = Integer(id.to_s, 10)
      record = to_a.find { |r| r.id == cast }
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountReachFilter with 'id'=#{id.inspect}"
    rescue ArgumentError, TypeError
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountReachFilter with 'id'=#{id.inspect}"
    end
    def find_by(conditions) = where(conditions).first
    def find_by!(conditions) = find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountReachFilter")
    def delete_all
      ids = self.ids
      return 0 if ids.empty?

      AccountReachFilter.write { |db| AccountReachFilterQueries::DeleteByIds.call(db, ids: ids) }
      @rows = []
      ids.size
    end
    def destroy_all
      to_a.each(&:destroy)
      0
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)

    def self.load_rows(parts, binds)
      rows = AccountReachFilter.read do |db|
        AccountReachFilterQueries::Collection.variant(*parts.uniq).call(db, **binds)
      end
      rows.map { |row| AccountReachFilter.instantiate(row.attributes) }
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
        when :account_id
          if value.nil?
            parts << :id_null
          elsif value.is_a?(Array)
            parts << :account_ids
            binds[:account_ids] = value.map(&:to_i)
          else
            parts << :account_id
            binds[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
          end
        when :saturated
          parts << (value ? :saturated : :not_saturated)
        else
          raise NotImplementedError, "unsupported AccountReachFilter filter #{key}"
        end
      end
      @conditions.merge!(conditions.transform_keys(&:to_sym))
      @rows = nil
    end

    def apply_negated_conditions(conditions)
      conditions.each do |key, value|
        case key.to_sym
        when :saturated
          raise NotImplementedError, 'unsupported negated AccountReachFilter filter' unless value == true

          parts << :not_saturated
        else
          raise NotImplementedError, "unsupported negated AccountReachFilter filter #{key}"
        end
      end
      @rows = nil
    end
  end

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :bloom_filter, ByteaType.new
  attribute :salt, :string
  attribute :saturated, :boolean, default: false
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  class << self
    include Redisable
    include AuthorizedFetchHelper

    def table_name = 'account_reach_filters'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'AccountReachFilter')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'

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
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountReachFilter with 'id'=#{id.inspect}" unless cast

      row = read { |db| AccountReachFilterQueries::Find.call(db, id: cast) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountReachFilter with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      return nil if attributes.nil?

      attrs = attributes.transform_keys(&:to_sym)
      if attrs.size == 1
        key, value = attrs.first
        case key
        when :account_id
          return nil if value.nil?

          row = read { |db| AccountReachFilterQueries::FindByAccountId.call(db, account_id: value.to_i) }
          return row && instantiate(row.attributes)
        when :id
          return nil if value.nil?

          cast = cast_id(value)
          return nil unless cast

          row = read { |db| AccountReachFilterQueries::Find.call(db, id: cast) }
          return row && instantiate(row.attributes)
        end
      end
      where(attrs).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountReachFilter")
    end

    def where(conditions = nil)
      Collection.new.where(conditions)
    end

    def all
      Collection.new
    end
    alias unscoped all

    def exists?(conditions = {})
      where(conditions).exists?
    end

    def count(conditions = nil)
      return where(conditions).count unless conditions.nil?

      read { |db| AccountReachFilterQueries::Count.call(db) }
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

    def record_reach_for(account_id, inbox_url)
      return AccountReachFilter.where(account_id: account_id).delete_all unless actors_require_signature?
      return if inbox_url.blank?

      account_reach_filter_id = AccountReachFilter.where(account_id: account_id, saturated: false).pick(:id)
      return if account_reach_filter_id.nil?

      with_redis do |redis|
        redis.sadd("account_reach:#{account_reach_filter_id}:to_add", Addressable::URI.parse(inbox_url).normalized_host)
      end

      UpdateAccountReachWorker.perform_in(DEBOUNCE_DELAY, account_reach_filter_id)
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

  def account
    assigned_association(:account) || (account_id ? Account.find_by(id: account_id) : nil)
  end

  def account=(record)
    remember_association(:account, record)
    self.account_id = record&.id
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @bloom_filters = nil
    @saved_changes = {}
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
    set_salt
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    @bloom_filters = nil
    @saved_changes = {}
    attributes.each { |key, value| self[key] = value if COLUMN_NAMES.include?(key) }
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

  def bloom_filter=(value)
    @bloom_filters = nil
    self[:bloom_filter] = value
  end

  def bloom_filters
    @bloom_filters ||= BloomFilterSerializer.load(self[:bloom_filter])
  end

  def bloom_filters=(value)
    @bloom_filters = value
    self[:bloom_filter] = BloomFilterSerializer.dump(value)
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

  def saturated? = !!self[:saturated]

  def add(*hosts)
    return if saturated? || hosts.empty?

    bloom_filters << BloomFit.new(capacity: BLOOM_FILTER_TARGET_CAPACITIES.first, false_positive_rate: TARGET_FALSE_POSITIVE_RATE) if bloom_filters.empty?

    next_filter_class = bloom_filters.size
    threshold = ((next_filter_class >= BLOOM_FILTER_TARGET_CAPACITIES.size ? TARGET_SATURATION_FALSE_POSITIVE_RATE : TARGET_FALSE_POSITIVE_RATE)**(1.0 / bloom_filters.last.k)) * bloom_filters.last.m

    hosts.each do |host|
      next if include?(host)

      bloom_filters.last.add("#{salt}:#{host}")
      next if bloom_filters.last.set_bits < threshold

      if next_filter_class < BLOOM_FILTER_TARGET_CAPACITIES.size
        bloom_filters << BloomFit.new(capacity: BLOOM_FILTER_TARGET_CAPACITIES[next_filter_class], false_positive_rate: TARGET_FALSE_POSITIVE_RATE)

        next_filter_class = bloom_filters.size
        threshold = ((next_filter_class >= BLOOM_FILTER_TARGET_CAPACITIES.size ? TARGET_SATURATION_FALSE_POSITIVE_RATE : TARGET_FALSE_POSITIVE_RATE)**(1.0 / bloom_filters.last.k)) * bloom_filters.last.m
      else
        update!(saturated: true, bloom_filter: nil)
        break
      end
    end
  end

  def include?(host)
    return true if saturated?

    bloom_filters.any? { |filter| filter.include?("#{salt}:#{host}") }
  end

  def filter_inboxes(inboxes)
    return inboxes if destroyed? || saturated?

    process_queued_additions_with_lock!

    return inboxes if saturated?
    return [] if bloom_filters.all?(&:blank?)

    inboxes.filter do |url|
      include?(Addressable::URI.parse(url).normalized_host)
    rescue StandardError
      true
    end
  end

  def process_queued_additions!
    with_redis do |redis|
      reload
      loop do
        domains = redis.spop("account_reach:#{id}:to_add", BATCH_SIZE)
        break if domains.blank?

        add(*domains)
      end
    end

    save!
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

    row = self.class.read { |db| AccountReachFilterQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountReachFilter with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    self
  end

  def destroy
    return false if @destroyed

    self.class.write { |db| AccountReachFilterQueries::Delete.call(db, id: id) }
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

  def set_salt
    self.salt ||= SecureRandom.alphanumeric(4)
  end

  def bloom_filter_hex
    bytes = @bloom_filters ? BloomFilterSerializer.dump(@bloom_filters) : self[:bloom_filter]
    bytes.nil? ? nil : bytes.unpack1('H*')
  end

  def insert_record
    set_salt
    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= Time.current.floor(6)
    binds = insert_binds
    row = self.class.write do |db|
      if id.present?
        AccountReachFilterQueries::InsertWithId.call(db, **binds.merge(id: id))
      else
        AccountReachFilterQueries::Insert.call(db, **binds)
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
      AccountReachFilterQueries::UpdateAll.call(
        db,
        account_id: account_id,
        bloom_filter_hex: bloom_filter_hex,
        salt: salt,
        saturated: saturated?,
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
      bloom_filter_hex: bloom_filter_hex,
      salt: salt,
      saturated: saturated?,
      created_at: created_at,
      updated_at: updated_at,
    }
  end

  def process_queued_additions_with_lock!
    return unless persisted?
    raise 'AccountReachFilter changes need to be performed with a lock' if changed?

    with_redis_lock("consolidate_account_reach_filter:#{id}", autorelease: 5.minutes) do
      reload
      process_queued_additions!
    end
  end
end
