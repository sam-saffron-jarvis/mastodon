# frozen_string_literal: true

class SeveredRelationship
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  DIRECTIONS = { 'passive' => 0, 'active' => 1 }.freeze
  COLUMN_NAMES = %w(id direction languages notify show_reblogs created_at updated_at local_account_id relationship_severance_event_id remote_account_id).freeze

  class ArrayType < ActiveModel::Type::Value
    def cast(value)
      return nil if value.nil?
      return value if value.is_a?(Array)

      str = value.to_s
      if str.start_with?('{') && str.end_with?('}')
        PG::TextDecoder::Array.new.decode(str)
      else
        str.split(',').map(&:strip).reject(&:empty?)
      end
    rescue StandardError
      []
    end
  end

  attribute :id, :integer, limit: 8
  attribute :direction, :integer, default: 0
  attribute :languages, ArrayType.new
  attribute :notify, :boolean
  attribute :show_reblogs, :boolean
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :local_account_id, :integer, limit: 8
  attribute :relationship_severance_event_id, :integer, limit: 8
  attribute :remote_account_id, :integer, limit: 8

  class Collection
    include Enumerable
    attr_reader :conditions, :parts, :binds

    def initialize(rows, conditions = {}, parts = [], binds = {})
      @rows = rows
      @conditions = conditions
      @parts = parts
      @binds = binds
    end

    def each(&b) = @rows.each(&b)
    def to_a = @rows
    def empty? = @rows.empty?
    def any?(*a, &b) = @rows.any?(*a, &b)
    def first = @rows.first
    def last = @rows.last
    def size = @rows.size
    alias length size
    def count = @rows.size
    def find_each(&b) = @rows.each(&b)
    def includes(*) = self
    def reorder(*) = self
    def order(*) = self
    def select(*) = self
    def limit(*) = self
    def pluck(*cols) = @rows.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def find(id)
      @rows.find { |r| r.id == id.to_i } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find SeveredRelationship with 'id'=#{id.inspect}")
    end
    def destroy_all
      @rows.each(&:destroy)
      0
    end
    def delete_all
      @rows.each(&:destroy)
      0
    end
    def create(attrs = {}) = SeveredRelationship.create(@conditions.merge(attrs))
    def create!(attrs = {}) = SeveredRelationship.create!(@conditions.merge(attrs))
    def with_parts(extra_parts, extra_binds = {})
      all_parts = (parts + extra_parts).uniq
      rows = SeveredRelationship.read { |db| SeveredRelationshipQueries::Collection.variant(*all_parts).call(db, **binds.merge(extra_binds)) }
      Collection.new(rows.map { |row| SeveredRelationship.instantiate(row.attributes) }, conditions, all_parts, binds.merge(extra_binds))
    end
    def active = with_parts([:active])
    def passive = with_parts([:passive])
    def about_local_account(account)
      with_parts([], {}).tap do |c|
        c.instance_variable_set(:@rows, c.to_a.select { |r| r.local_account_id == account.id })
      end
    end
    def about_remote_account(account)
      with_parts([], {}).tap do |c|
        c.instance_variable_set(:@rows, c.to_a.select { |r| r.remote_account_id == account.id })
      end
    end
  end

  class << self
    def table_name = 'severed_relationships'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'SeveredRelationship')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def directions = DIRECTIONS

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
      row = read { |db| SeveredRelationshipQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find SeveredRelationship with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      where(attributes).first
    end

    def where(conditions = nil)
      conditions = (conditions || {}).transform_keys(&:to_sym)
      parts = []
      binds = {}
      conditions.each do |key, value|
        case key
        when :id
          if value.is_a?(Array)
            parts << :ids
            binds[:ids] = value.map(&:to_i)
          else
            parts << :id
            binds[:id] = value.to_i
          end
        when :local_account_id
          parts << :local_account_id
          binds[:local_account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :remote_account_id
          parts << :remote_account_id
          binds[:remote_account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :local_account
          parts << :local_account_id
          binds[:local_account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :remote_account
          parts << :remote_account_id
          binds[:remote_account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :relationship_severance_event_id
          parts << :event_id
          binds[:relationship_severance_event_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :relationship_severance_event
          parts << :event_id
          binds[:relationship_severance_event_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :direction
          name = value.to_s
          parts << (name == 'active' ? :active : :passive)
        else
          raise NotImplementedError, "unsupported SeveredRelationship filter #{key}"
        end
      end
      rows = parts.empty? ? read { |db| SeveredRelationshipQueries::Collection.call(db) } : read { |db| SeveredRelationshipQueries::Collection.variant(*parts).call(db, **binds) }
      Collection.new(rows.map { |row| instantiate(row.attributes) }, conditions, parts, binds)
    end

    def where_not_local(conditions = {})
      where(conditions)
    end

    def about_local_account(account)
      where(local_account_id: account.id)
    end

    def about_remote_account(account)
      where(remote_account_id: account.id)
    end

    def active
      rows = read { |db| SeveredRelationshipQueries::Collection.variant(:active).call(db) }
      Collection.new(rows.map { |row| instantiate(row.attributes) })
    end

    def passive
      rows = read { |db| SeveredRelationshipQueries::Collection.variant(:passive).call(db) }
      Collection.new(rows.map { |row| instantiate(row.attributes) })
    end

    def insert_all(rows)
      now = Time.current.floor(6)
      payload = rows.map do |row|
        attrs = row.transform_keys(&:to_sym)
        direction = attrs[:direction].is_a?(String) || attrs[:direction].is_a?(Symbol) ? DIRECTIONS[attrs[:direction].to_s] : attrs[:direction].to_i
        {
          local_account_id: attrs[:local_account_id],
          remote_account_id: attrs[:remote_account_id],
          relationship_severance_event_id: attrs[:relationship_severance_event_id],
          direction: direction,
          show_reblogs: attrs[:show_reblogs],
          notify: attrs[:notify],
          languages: attrs[:languages] || [],
        }
      end
      write { |db| SeveredRelationshipQueries::InsertAll.call(db, rows: JSON.generate(payload), now: now) }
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
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    if attributes
      attrs = attributes.respond_to?(:to_h) ? attributes.to_h.transform_keys(&:to_sym) : attributes
      attrs = attrs.merge(direction: cast_direction(attrs[:direction])) if attrs.is_a?(Hash) && attrs.key?(:direction)
      assign_attributes(attrs)
    end
    @original_attributes = current_attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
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
  def changed? = true
  def has_changes_to_save? = changed?

  def cast_direction(value)
    return value if value.is_a?(Integer)
    return nil if value.nil?

    DIRECTIONS[value.to_s]
  end

  def direction
    DIRECTIONS.key(self[:direction]) || self[:direction]
  end

  def direction=(value)
    self[:direction] = cast_direction(value)
  end

  def active? = self[:direction] == 1
  def passive? = self[:direction] == 0

  def local_account = assigned_association(:local_account) || Account.find_by(id: local_account_id)
  def remote_account = assigned_association(:remote_account) || Account.find_by(id: remote_account_id)
  def relationship_severance_event = assigned_association(:relationship_severance_event) || RelationshipSeveranceEvent.find_by(id: relationship_severance_event_id)
  def local_account=(value)
    remember_association(:local_account, value)
    self.local_account_id = value&.id
  end
  def remote_account=(value)
    remember_association(:remote_account, value)
    self.remote_account_id = value&.id
  end
  def relationship_severance_event=(value)
    remember_association(:relationship_severance_event, value)
    self.relationship_severance_event_id = value&.id
  end

  def account
    active? ? local_account : remote_account
  end

  def target_account
    active? ? remote_account : local_account
  end

  def save(**options)
    persist_assigned_association(:local_account, :local_account_id)
    persist_assigned_association(:remote_account, :remote_account_id)
    persist_assigned_association(:relationship_severance_event, :relationship_severance_event_id)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys.except(:id, :direction).merge(direction_value: self[:direction])
      row = self.class.write do |db|
        id.present? ? SeveredRelationshipQueries::InsertWithId.call(db, **binds.merge(id: id)) : SeveredRelationshipQueries::Insert.call(db, **binds)
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    else
      self.updated_at = Time.current.floor(6)
      binds = attributes.symbolize_keys.except(:created_at, :direction).merge(id: id, updated_at: updated_at, direction_value: self[:direction])
      row = self.class.write { |db| SeveredRelationshipQueries::UpdateAll.call(db, **binds) }
      self.updated_at = row&.updated_at || updated_at
    end
    @original_attributes = current_attributes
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

  def destroy
    self.class.write { |db| SeveredRelationshipQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
end
