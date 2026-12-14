# frozen_string_literal: true

class RelationshipSeveranceEvent
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes

  TYPES = { 'domain_block' => 0, 'user_domain_block' => 1, 'account_suspension' => 2 }.freeze
  COLUMN_NAMES = %w(id purged target_name type created_at updated_at).freeze

  attribute :id, :integer, limit: 8
  attribute :purged, :boolean, default: false
  attribute :target_name, :string
  attribute :type, :integer
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  class Collection
    include Enumerable
    def initialize(rows) = @rows = rows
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
    def find(id)
      @rows.find { |r| r.id == id.to_i } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find RelationshipSeveranceEvent with 'id'=#{id.inspect}")
    end
    def find_by(attributes) = @rows.find { |r| attributes.all? { |k, v| r.public_send(k.to_s) == v } }
  end

  class << self
    def table_name = 'relationship_severance_events'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'RelationshipSeveranceEvent')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def types = TYPES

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
      row = read { |db| RelationshipSeveranceEventQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find RelationshipSeveranceEvent with 'id'=#{id.inspect}"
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
        when :about_account
          parts << :about_account
          binds[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :account
          parts << :about_account
          binds[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        else
          raise NotImplementedError, "unsupported RelationshipSeveranceEvent filter #{key}"
        end
      end
      rows = parts.empty? ? read { |db| RelationshipSeveranceEventQueries::Collection.call(db) } : read { |db| RelationshipSeveranceEventQueries::Collection.variant(*parts).call(db, **binds) }
      Collection.new(rows.map { |row| instantiate(row.attributes) })
    end

    def about_local_account(account)
      where(about_account: account)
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
      attrs = attrs.merge(type: cast_type(attrs[:type])) if attrs.is_a?(Hash) && attrs.key?(:type)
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
  def current_attributes = COLUMN_NAMES.index_with { |n| n == 'type' ? self[:type] : self[n] }
  def attributes = COLUMN_NAMES.index_with { |n| n == 'type' ? self[:type] : self[n] }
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

  def cast_type(value)
    return value if value.is_a?(Integer)
    return nil if value.nil?

    TYPES[value.to_s]
  end

  def type
    TYPES.key(self[:type]) || self[:type]
  end

  def type=(value)
    self[:type] = cast_type(value)
  end

  TYPES.each_key do |name|
    define_method(:"#{name}?") { self[:type] == TYPES[name] }
  end

  def purged? = !!self[:purged]

  def severed_relationships
    SeveredRelationship.where(relationship_severance_event_id: id)
  end

  def affected_local_accounts
    ids = severed_relationships.pluck(:local_account_id).uniq
    ids.empty? ? Account.none : Account.where(id: ids)
  end

  def import_from_active_follows!(follows)
    import_from_follows!(follows, true)
  end

  def import_from_passive_follows!(follows)
    import_from_follows!(follows, false)
  end

  def save(**options)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.purged = false if purged.nil?
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys.except(:id, :type).merge(type_value: self[:type])
      row = self.class.write do |db|
        id.present? ? RelationshipSeveranceEventQueries::InsertWithId.call(db, **binds.merge(id: id)) : RelationshipSeveranceEventQueries::Insert.call(db, **binds)
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    else
      self.updated_at = Time.current.floor(6)
      binds = attributes.symbolize_keys.except(:created_at, :type).merge(id: id, updated_at: updated_at, type_value: self[:type])
      row = self.class.write { |db| RelationshipSeveranceEventQueries::UpdateAll.call(db, **binds) }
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

  def destroy
    self.class.write { |db| RelationshipSeveranceEventQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end

  private

  def import_from_follows!(follows, active)
    rows = follows.pluck(:account_id, :target_account_id, :show_reblogs, :notify, :languages).map do |account_id, target_account_id, show_reblogs, notify, languages|
      {
        local_account_id: active ? account_id : target_account_id,
        remote_account_id: active ? target_account_id : account_id,
        show_reblogs: show_reblogs,
        notify: notify,
        languages: languages,
        relationship_severance_event_id: id,
        direction: active ? :active : :passive,
      }
    end
    SeveredRelationship.insert_all(rows)
  end
end
