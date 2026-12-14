# frozen_string_literal: true

class AccountStatusesCleanupPolicy
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations
  include Redisable

  ALLOWED_MIN_STATUS_AGE = [
    1.week.seconds,
    2.weeks.seconds,
    1.month.seconds,
    2.months.seconds,
    3.months.seconds,
    6.months.seconds,
    1.year.seconds,
    2.years.seconds,
  ].freeze

  EXCEPTION_BOOLS = %w(keep_direct keep_pinned keep_polls keep_media keep_self_fav keep_self_bookmark).freeze
  EXCEPTION_THRESHOLDS = %w(min_favs min_reblogs).freeze
  EARLY_SEARCH_CUTOFF = 5_000

  COLUMN_NAMES = %w(
    id account_id created_at enabled keep_direct keep_media keep_pinned keep_polls
    keep_self_bookmark keep_self_fav min_favs min_reblogs min_status_age updated_at
  ).freeze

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

  class StatusesCollection
    include Enumerable

    def initialize(rows)
      @rows = rows
    end

    def each(&block) = @rows.each(&block)
    def to_a = @rows
    def empty? = @rows.empty?
    def count = @rows.size
    def size = @rows.size
    def first(*) = @rows.first(*)
    def last = @rows.last
    def ids = @rows.map(&:id)
    def pluck(*columns) = @rows.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
    def reorder(*) = self
    def where(conditions = nil)
      return self if conditions.nil? || conditions.empty?

      StatusesCollection.new(@rows.select { |r| conditions.all? { |k, v| r.public_send(k) == v } })
    end
    def limit(value) = StatusesCollection.new(@rows.first(value.to_i))
    def find_each(order: nil, &block)
      rows = order.to_s == 'asc' ? @rows.sort_by(&:id) : @rows
      rows.each(&block)
    end
  end

  class Collection
    include Enumerable

    attr_reader :rows

    def initialize(rows)
      @rows = rows
    end

    def each(&block) = @rows.each(&block)
    def to_a = @rows
    alias to_ary to_a
    def empty? = @rows.empty?
    def any?(*args, &block) = @rows.any?(*args, &block)
    def size = @rows.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? @rows.size : @rows.count(*args, &block)
    def first(*) = @rows.first(*)
    def last = @rows.last
    def pluck(*columns) = @rows.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
    def ids = pluck(:id)
    def find_each(order: nil, &block)
      rows = order.to_s == 'asc' ? @rows.sort_by(&:id) : @rows
      rows.each(&block)
    end
    def where(conditions = nil)
      return self if conditions.nil? || conditions.empty?

      Collection.new(@rows.select { |r| matches?(r, conditions) })
    end
    def or(other)
      Collection.new((@rows + other.to_a).uniq(&:id))
    end
    def destroy_all
      to_a.each(&:destroy)
      0
    end
    alias delete_all destroy_all

    private

    def matches?(record, conditions)
      conditions.all? do |key, value|
        actual = record.public_send(key)
        case value
        when Range
          value.cover?(actual)
        when Array
          if value.any? { |v| v.respond_to?(:id) }
            value.map { |v| v.respond_to?(:id) ? v.id : v }.include?(actual)
          else
            value.include?(actual)
          end
        else
          value.respond_to?(:id) && !value.is_a?(Integer) ? value.id == actual : actual == value
        end
      end
    end
  end

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :enabled, :boolean, default: true
  attribute :keep_direct, :boolean, default: true
  attribute :keep_media, :boolean, default: false
  attribute :keep_pinned, :boolean, default: true
  attribute :keep_polls, :boolean, default: false
  attribute :keep_self_bookmark, :boolean, default: true
  attribute :keep_self_fav, :boolean, default: true
  attribute :min_favs, :integer
  attribute :min_reblogs, :integer
  attribute :min_status_age, :integer, default: 1_209_600
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  class << self
    def table_name = 'account_statuses_cleanup_policies'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'AccountStatusesCleanupPolicy')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'
    def connection_pool = nil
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
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStatusesCleanupPolicy with 'id'=#{id.inspect}" unless cast

      row = read { |db| AccountStatusesCleanupPolicyQueries::Find.call(db, id: cast) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStatusesCleanupPolicy with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      return nil if attributes.nil?

      attrs = attributes.transform_keys(&:to_sym)
      if attrs.size == 1
        key, value = attrs.first
        case key
        when :account_id
          return nil if value.nil?

          row = read { |db| AccountStatusesCleanupPolicyQueries::FindByAccountId.call(db, account_id: value.to_i) }
          return row && instantiate(row.attributes)
        when :id
          return nil if value.nil?

          cast = cast_id(value)
          return nil unless cast

          row = read { |db| AccountStatusesCleanupPolicyQueries::Find.call(db, id: cast) }
          return row && instantiate(row.attributes)
        end
      end
      where(attrs).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStatusesCleanupPolicy")
    end

    def all
      where
    end
    alias unscoped all

    def where(conditions = nil)
      normalized = (conditions || {}).transform_keys(&:to_sym)
      parts = []
      binds = {}
      normalized.each do |key, value|
        case key
        when :enabled
          raise NotImplementedError, 'AccountStatusesCleanupPolicy enabled false filter is unsupported' unless value == true

          parts << :enabled
        when :account_id
          if value.nil?
            parts << :account_id_null
          else
            parts << :account_id
            binds[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
          end
        when :id
          if value.nil?
            parts << :id_null
          elsif value.is_a?(Range)
            raise NotImplementedError, 'AccountStatusesCleanupPolicy id range filter is unsupported'
          elsif value.is_a?(Array)
            raise NotImplementedError, 'AccountStatusesCleanupPolicy id array filter is unsupported'
          else
            parts << :id
            binds[:id] = value.to_i
          end
        else
          raise NotImplementedError, "unsupported AccountStatusesCleanupPolicy filter #{key}"
        end
      end
      rows = if parts.empty?
               read { |db| AccountStatusesCleanupPolicyQueries::Collection.call(db) }
             else
               read { |db| AccountStatusesCleanupPolicyQueries::Collection.variant(*parts.uniq).call(db, **binds) }
             end
      Collection.new(rows.map { |row| instantiate(row.attributes) })
    end

    def count(conditions = nil)
      return where(conditions).count unless conditions.nil?

      read { |db| AccountStatusesCleanupPolicyQueries::Count.call(db) }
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

    private

    def cast_id(value)
      return value if value.is_a?(Integer)
      return nil if value.nil?

      Integer(value.to_s, 10)
    rescue ArgumentError, TypeError
      nil
    end
  end

  validates :min_status_age, inclusion: { in: ALLOWED_MIN_STATUS_AGE }
  validates :min_favs, numericality: { greater_than_or_equal_to: 1, allow_nil: true }
  validates :min_reblogs, numericality: { greater_than_or_equal_to: 1, allow_nil: true }
  validate :validate_local_account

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

  def [](attribute) = @attributes.fetch_value(attribute.to_s)
  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end

  def current_attributes = COLUMN_NAMES.index_with { |name| self[name] }
  def attributes = current_attributes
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

  def attribute_change_to_be_saved(name)
    changes[name.to_s]
  end

  def association(name)
    raise ArgumentError, "unsupported AccountStatusesCleanupPolicy association #{name}" unless name.to_sym == :account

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

  def statuses_to_delete(limit = 50, max_id = nil, min_id = nil)
    snowflake_id = Mastodon::Snowflake.id_at(min_status_age.seconds.ago, with_random: false)
    max_id = snowflake_id if max_id.nil? || snowflake_id < max_id
    min_id ||= 0

    parts = []
    binds = { account_id: account_id, min_id: min_id, max_id: max_id, limit: limit }
    parts << :exclude_direct if keep_direct?
    parts << :exclude_pinned if keep_pinned?
    parts << :exclude_polls if keep_polls?
    parts << :exclude_media if keep_media?
    parts << :exclude_self_fav if keep_self_fav?
    parts << :exclude_self_bookmark if keep_self_bookmark?
    unless min_reblogs.nil?
      parts << :min_reblogs
      binds[:min_reblogs] = min_reblogs
    end
    unless min_favs.nil?
      parts << :min_favs
      binds[:min_favs] = min_favs
    end

    rows = self.class.read do |db|
      if parts.empty?
        AccountStatusesCleanupPolicyQueries::StatusesToDelete.call(db, **binds)
      else
        AccountStatusesCleanupPolicyQueries::StatusesToDelete.variant(*parts).call(db, **binds)
      end
    end
    StatusesCollection.new(rows.map { |row| Status.instantiate(row.attributes) })
  end

  def compute_cutoff_id
    min_id = last_inspected || 0
    max_id = Mastodon::Snowflake.id_at(min_status_age.seconds.ago, with_random: false)
    value = self.class.read do |db|
      AccountStatusesCleanupPolicyQueries::ComputeCutoffId.call(
        db,
        account_id: account_id,
        min_id: min_id,
        max_id: max_id,
        limit: EARLY_SEARCH_CUTOFF
      )
    end
    value&.to_i
  end

  def record_last_inspected(last_id)
    redis.set("account_cleanup:#{account_id}", last_id, ex: 2.weeks.seconds)
  end

  def last_inspected
    redis.get("account_cleanup:#{account_id}")&.to_i
  end

  def invalidate_last_inspected(status, action)
    last_value = last_inspected
    return if last_value.nil? || status.id > last_value || status.account_id != account_id

    case action
    when :unbookmark
      return unless keep_self_bookmark?
    when :unfav
      return unless keep_self_fav?
    when :unpin
      return unless keep_pinned?
    end

    record_last_inspected(status.id)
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

  def reload
    return self if new_record?

    row = self.class.read { |db| AccountStatusesCleanupPolicyQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountStatusesCleanupPolicy with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    self
  end

  def destroy
    return false if @destroyed

    self.class.write { |db| AccountStatusesCleanupPolicyQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  alias destroy! destroy

  def ==(other) = other.instance_of?(self.class) && id.present? && other.id == id
  alias eql? ==
  def hash = id.nil? ? object_id.hash : [self.class, id].hash

  def enabled? = !!self[:enabled]
  def keep_direct? = !!self[:keep_direct]
  def keep_media? = !!self[:keep_media]
  def keep_pinned? = !!self[:keep_pinned]
  def keep_polls? = !!self[:keep_polls]
  def keep_self_bookmark? = !!self[:keep_self_bookmark]
  def keep_self_fav? = !!self[:keep_self_fav]

  private

  def validate_local_account
    errors.add(:account, :invalid) unless account&.local?
  end

  def update_last_inspected
    if EXCEPTION_BOOLS.filter_map { |name| attribute_change_to_be_saved(name) }.include?([true, false])
      redis.del("account_cleanup:#{account_id}")
    end
    redis.del("account_cleanup:#{account_id}") if EXCEPTION_THRESHOLDS.filter_map { |name| attribute_change_to_be_saved(name) }.any? { |old, new| old.present? && (new.nil? || new > old) }
  end

  def insert_record
    update_last_inspected
    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= Time.current.floor(6)
    binds = insert_binds
    row = self.class.write do |db|
      if id.present?
        AccountStatusesCleanupPolicyQueries::InsertWithId.call(db, **binds.merge(id: id))
      else
        AccountStatusesCleanupPolicyQueries::Insert.call(db, **binds)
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
    update_last_inspected
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      AccountStatusesCleanupPolicyQueries::UpdateAll.call(db, **update_binds.merge(id: id, updated_at: updated_at))
    end
    self.updated_at = row&.updated_at || updated_at
    @original_attributes = current_attributes
    @new_record = false
    true
  end

  def insert_binds
    {
      account_id: account_id,
      enabled: enabled?,
      keep_direct: keep_direct?,
      keep_media: keep_media?,
      keep_pinned: keep_pinned?,
      keep_polls: keep_polls?,
      keep_self_bookmark: keep_self_bookmark?,
      keep_self_fav: keep_self_fav?,
      min_favs: min_favs,
      min_reblogs: min_reblogs,
      min_status_age: min_status_age,
      created_at: created_at,
      updated_at: updated_at,
    }
  end

  def update_binds
    {
      account_id: account_id,
      enabled: enabled?,
      keep_direct: keep_direct?,
      keep_media: keep_media?,
      keep_pinned: keep_pinned?,
      keep_polls: keep_polls?,
      keep_self_bookmark: keep_self_bookmark?,
      keep_self_fav: keep_self_fav?,
      min_favs: min_favs,
      min_reblogs: min_reblogs,
      min_status_age: min_status_age,
    }
  end

end
