# frozen_string_literal: true

class AccountRelationshipSeveranceEvent
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  COLUMN_NAMES = %w(id followers_count following_count created_at updated_at account_id relationship_severance_event_id).freeze

  attribute :id, :integer, limit: 8
  attribute :followers_count, :integer, default: 0
  attribute :following_count, :integer, default: 0
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :account_id, :integer, limit: 8
  attribute :relationship_severance_event_id, :integer, limit: 8

  class Collection
    include Enumerable
    attr_reader :conditions
    def initialize(rows, conditions = {})
      @rows = rows
      @conditions = conditions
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
    def order(*) = self
    def reorder(*) = self
    def limit(*) = self
    def pluck(*cols) = @rows.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def find(id)
      candidate = @rows.find { |r| r.id == id.to_i }
      if candidate.nil? || (@conditions[:account_id] && candidate.account_id != @conditions[:account_id])
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountRelationshipSeveranceEvent with 'id'=#{id.inspect}"
      end
      candidate
    end
    def find_by(attributes) = @rows.find { |r| attributes.all? { |k, v| r.public_send(k.to_s) == v } }
    def destroy_all
      @rows.each(&:destroy)
      0
    end
  end

  class << self
    def table_name = 'account_relationship_severance_events'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'AccountRelationshipSeveranceEvent')
    def column_names = COLUMN_NAMES
    def ignored_columns = []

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

    def first
      row = read { |db| AccountRelationshipSeveranceEventQueries::Collection.variant(:chronological, :limit).call(db, limit: 1) }.first
      instantiate(row.attributes) if row
    end

    def find(id)
      row = read { |db| AccountRelationshipSeveranceEventQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountRelationshipSeveranceEvent with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      where(attributes).first
    end

    def where(conditions = nil)
      conditions = (conditions || {}).transform_keys(&:to_sym)
      parts = []
      binds = {}
      normalized = {}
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
        when :account, :account_id
          account_id = value.respond_to?(:id) ? value.id : value.to_i
          normalized[:account_id] = account_id
          parts << :account_id
          binds[:account_id] = account_id
        when :relationship_severance_event_id
          parts << :event_id
          binds[:relationship_severance_event_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :relationship_severance_event
          parts << :event_id
          binds[:relationship_severance_event_id] = value.respond_to?(:id) ? value.id : value.to_i
        else
          raise NotImplementedError, "unsupported AccountRelationshipSeveranceEvent filter #{key}"
        end
      end
      rows = parts.empty? ? read { |db| AccountRelationshipSeveranceEventQueries::Collection.call(db) } : read { |db| AccountRelationshipSeveranceEventQueries::Collection.variant(*parts).call(db, **binds) }
      Collection.new(rows.map { |row| instantiate(row.attributes) }, normalized)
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
    assign_attributes(attributes) if attributes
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
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false
  def changed? = true
  def has_changes_to_save? = changed?

  def account = assigned_association(:account) || Account.find_by(id: account_id)
  def account=(value)
    remember_association(:account, value)
    self.account_id = value&.id
  end
  def relationship_severance_event
    assigned_association(:relationship_severance_event) || (RelationshipSeveranceEvent.find_by(id: relationship_severance_event_id) if relationship_severance_event_id)
  end
  def relationship_severance_event=(value)
    remember_association(:relationship_severance_event, value)
    self.relationship_severance_event_id = value&.id
  end

  def type = relationship_severance_event&.type
  def target_name = relationship_severance_event&.target_name
  def purged = relationship_severance_event&.purged
  def purged? = !!purged

  def severed_relationships
    relationship_severance_event ? relationship_severance_event.severed_relationships : SeveredRelationship.where(relationship_severance_event_id: 0)
  end

  def identifier
    "#{target_name}-#{created_at.to_date.iso8601}"
  end

  def set_relationships_count!
    local = severed_relationships.about_local_account(account)
    self.followers_count = local.passive.count
    self.following_count = local.active.count
  end

  def save(**options)
    persist_assigned_association(:account, :account_id)
    persist_assigned_association(:relationship_severance_event, :relationship_severance_event_id)
    set_relationships_count! if new_record?
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys
      row = self.class.write do |db|
        id.present? ? AccountRelationshipSeveranceEventQueries::InsertWithId.call(db, **binds) : AccountRelationshipSeveranceEventQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| AccountRelationshipSeveranceEventQueries::UpdateAll.call(db, **attributes.symbolize_keys.merge(id: id, updated_at: updated_at)) }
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
    self.class.write { |db| AccountRelationshipSeveranceEventQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
end
