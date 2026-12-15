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

  class Collection
    include Enumerable
    attr_reader :conditions, :parts, :binds

    def initialize(rows = nil, conditions = {}, parts = [], binds = {}, loader = nil, create_with = {})
      @rows = rows
      @conditions = conditions.dup
      @parts = parts.dup
      @binds = binds.dup
      @loader = loader
      @create_with = create_with.dup
    end

    def each(&b) = to_a.each(&b)
    def to_a
      @rows ||= @loader ? @loader.call(self) : []
    end
    alias to_ary to_a
    def loaded? = !@rows.nil?
    def empty? = to_a.empty?
    def any?(*a, &b) = to_a.any?(*a, &b)
    def first = to_a.first
    def last = to_a.last
    def size = to_a.size
    alias length size
    def count(*a, &b)
      return to_a.count(*a, &b) if a.any? || b
      @rows = nil if @loader

      to_a.size
    end
    def exists?(conditions = nil)
      conditions.nil? ? any? : where(conditions).any?
    end
    def find_by(conditions)
      where(conditions).first
    end
    def find(id)
      to_a.find { |r| r.id == id.to_i } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Block with 'id'=#{id.inspect}")
    end
    def find_each(&b) = to_a.each(&b)
    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size.to_i) { |batch| yield batch }
    end
    def in_batches(of: 1000, &block)
      return enum_for(:in_batches, of:) unless block

      to_a.each_slice(of.to_i) { |batch| yield Collection.new(batch) }
    end
    def pluck(*cols) = to_a.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def includes(*)
      self
    end
    def preload(*)
      self
    end
    def joins(*)
      self
    end
    def eager_load(*)
      self
    end
    def reorder(ordering = nil)
      column, direction = ordering.is_a?(Hash) ? ordering.first : [ordering, :asc]
      raise ArgumentError, 'Block ordering supports id only' unless column.nil? || column.to_s == 'id'

      dup_collection.tap do |scope|
        scope.parts.reject! { |part| %i(latest ascending).include?(part) }
        scope.parts << (direction.to_s == 'desc' ? :latest : :ascending) if column
      end
    end
    alias order reorder

    def limit(value)
      dup_collection.tap do |scope|
        scope.parts << :limit
        scope.binds[:limit] = value.to_i
      end
    end

    def ids = pluck(:id)
    def reload
      @rows = nil
      to_a
      self
    end
    def merge(other)
      if other.class.name == 'Account::Collection' && other.send(:parts).include?(:without_suspended)
        dup_collection.tap { |c| c.send(:parts) << :target_without_suspended }
      else
        self
      end
    end
    def paginate_by_max_id(limit, max_id = nil, since_id = nil)
      c = dup_collection
      c.send(:parts) << :latest
      if max_id.present?
        c.send(:parts) << :id_lt
        c.send(:binds)[:max_id] = max_id.to_i
      end
      if since_id.present?
        c.send(:parts) << :id_gt
        c.send(:binds)[:since_id] = since_id.to_i
      end
      c.limit(limit)
    end
    def or(other)
      Collection.new(to_a + (other.respond_to?(:to_a) ? other.to_a : []))
    end
    def where(conditions = nil)
      return self if conditions.nil?

      dup_collection.tap { |c| c.send(:apply_conditions, conditions) }
    end
    def not(conditions)
      dup_collection.tap do |scope|
        conditions.each do |key, value|
          part = case key.to_sym
                 when :account_id then :except_account_ids
                 when :target_account_id then :except_target_account_ids
                 else raise ArgumentError, "Unsupported Block exclusion #{key.inspect}"
                 end
          ids = Array(value).filter_map { |item| cast_id(item) }
          scope.parts << part
          scope.binds[part] = (Array(scope.binds[part]) + ids).uniq
        end
      end
    end

    def create_with(attrs)
      dup_collection.tap { |c| c.instance_variable_set(:@create_with, attrs) }
    end
    def find_or_create_by(conditions, &block)
      existing = find_by(conditions)
      return existing if existing

      record = build(conditions)
      yield record if block
      record.save
      record
    end
    def find_or_create_by!(conditions, &block)
      existing = find_by(conditions)
      return existing if existing

      record = build(conditions)
      yield record if block
      record.save!
      record
    end
    def build(attrs = {})
      raise ArgumentError, 'cannot build from a non-scalar block scope' if parts.intersect?(%i(id_null account_ids target_account_ids except_account_ids except_target_account_ids))

      Block.new(normalize_attributes(@create_with.merge(attrs)).merge(normalize_attributes(@conditions)))
    end
    def create(attrs = {}, &block)
      record = build(attrs)
      yield record if block
      record.save
      record
    end
    def create!(attrs = {}, &block)
      record = build(attrs)
      yield record if block
      record.save!
      record
    end
    def destroy_all
      to_a.each(&:destroy)
      0
    end
    def delete_all
      to_a.each(&:delete)
      0
    end

    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    protected

    attr_reader :loader

    private

    def normalize_attributes(attrs)
      attrs.transform_keys(&:to_sym).each_with_object({}) do |(k, v), out|
        if %i(account target_account).include?(k)
          out[:"#{k}_id"] = v.respond_to?(:id) ? v.id : v
        else
          out[k] = v
        end
      end
    end

    def dup_collection
      Collection.new(@loader ? nil : @rows, @conditions, @parts, @binds, @loader, @create_with)
    end

    def apply_conditions(conditions)
      conditions.each do |key, value|
        case key.to_sym
        when :id
          apply_id_filter(:id, :ids, value)
        when :account, :account_id
          apply_id_filter(:account_id, :account_ids, value)
        when :target_account, :target_account_id
          apply_id_filter(:target_account_id, :target_account_ids, value)
        when :uri
          apply_filter(:uri, value)
        else
          raise NotImplementedError, "unsupported Block filter #{key}"
        end
      end
      @rows = nil
    end

    def apply_id_filter(singular, plural, value)
      if value.is_a?(Array)
        ids = value.filter_map { |item| cast_id(item) }
        ids &= binds[plural] if binds.key?(plural)
        parts << plural
        binds[plural] = ids
      elsif (id = cast_id(value))
        apply_filter(singular, id)
      else
        parts << :id_null
      end
    end

    def cast_id(value)
      Account.cast_id(value.is_a?(Account) ? value.id : value)
    end

    def apply_filter(key, value)
      if binds.key?(key) && binds[key] != value
        parts << :id_null
      else
        parts << key
        binds[key] = value
      end
    end
  end

  class << self
    def table_name = 'blocks'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Block')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'

    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false

    def reflect_on_association(name)
      case name.to_sym
      when :account
        User::AssociationReflection.new(name: :account, macro: :belongs_to, options: { class_name: 'Account', active_record: self, required: true, optional: false })
      when :target_account
        User::AssociationReflection.new(name: :target_account, macro: :belongs_to, options: { class_name: 'Account', active_record: self, required: true, optional: false })
      end
    end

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
      row = read { |db| BlockQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Block with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.transform_keys(&:to_sym)
      if attrs.size == 1 && attrs.key?(:id)
        return nil if attrs[:id].nil?

        return find(attrs[:id])
      end
      where(attrs).first
    rescue Mastodon::Persistence::RecordNotFound
      nil
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find Block')
    end

    def includes(*_associations)
      where
    end

    def eager_load(*_associations)
      where
    end

    def preload(*_associations)
      where
    end

    def joins(*_associations)
      where
    end

    def paginate_by_max_id(limit, max_id = nil, since_id = nil)
      where.paginate_by_max_id(limit, max_id, since_id)
    end

    def where(conditions = nil)
      normalized = normalize_conditions(conditions || {})
      base = Collection.new(nil, normalized, [], {}, method(:load_collection))
      base = base.where(conditions) if conditions && !conditions.empty?
      base
    end

    def exists?(conditions = {})
      where(conditions).exists?
    end

    def any?
      where.any?
    end

    def create(attributes = nil)
      record = new(normalize_condition_keys(attributes))
      record.save
      record
    end

    def create!(attributes = nil)
      record = new(normalize_condition_keys(attributes))
      record.save!
      record
    end

    def pair(account_id, target_account_id)
      read { |db| BlockQueries::ExistsPair.call(db, account_id: account_id, target_account_id: target_account_id) }
    end

    def normalize_condition_keys(attributes)
      return attributes unless attributes.is_a?(Hash)

      attributes.transform_keys(&:to_sym).each_with_object({}) do |(k, v), out|
        if %i(account target_account).include?(k)
          out[:"#{k}_id"] = v.respond_to?(:id) ? v.id : v
        else
          out[k] = v
        end
      end
    end

    def normalize_conditions(conditions)
      conditions.transform_keys(&:to_sym)
    end

    def load_collection(collection)
      parts = collection.send(:parts).uniq
      binds = collection.send(:binds)
      rows = if parts.empty?
               read { |db| BlockQueries::Collection.call(db) }
             else
               read { |db| BlockQueries::Collection.variant(*parts).call(db, **binds) }
             end
      rows.map { |row| instantiate(row.attributes) }
    end
  end

  validates :account, presence: { message: :required }
  validates :target_account, presence: { message: :required }
  validate :validate_uniqueness

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @preloaded = {}
    super()
    assign_attributes(Block.normalize_condition_keys(attributes)) if attributes
    @original_attributes = current_attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    @preloaded = {}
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

    existing = self.class.where(account_id: account_id, target_account_id: target_account_id).to_a
    existing.reject! { |b| b.id == id } if persisted?
    errors.add(:account_id, :taken) if existing.any?
  end

  def set_uri
    self.uri = ActivityPub::TagManager.instance.generate_uri_for(self) if uri.nil?
  end

  def local? = false

  def account
    loaded = @preloaded[:account]
    return loaded.target if loaded&.loaded?

    Account.find_by(id: account_id)
  end

  def target_account
    loaded = @preloaded[:target_account]
    return loaded.target if loaded&.loaded?

    Account.find_by(id: target_account_id)
  end

  def account=(value)
    remember_association(:account, value)
    association(:account).target = value
    self.account_id = value&.id
  end

  def target_account=(value)
    remember_association(:target_account, value)
    association(:target_account).target = value
    self.target_account_id = value&.id
  end

  def association(name)
    @preloaded[name.to_sym] ||= Account::PreloadedAssociation.new(name)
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
        id.present? ? BlockQueries::InsertWithId.call(db, **binds) : BlockQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
      @previously_new_record = true
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| BlockQueries::UpdateAll.call(db, **attributes.symbolize_keys.except(:created_at)) }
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

    affected = self.class.write { |db| BlockQueries::Delete.call(db, id:) } if persisted?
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
    self.class.write { |db| BlockQueries::Delete.call(db, id: id) }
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
