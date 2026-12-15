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
    def initialize(event_id)
      @event_id = event_id
    end

    def to_a
      SeveredRelationship.for_event(@event_id)
    end

    def create!(local_account:, remote_account:, direction:)
      record = SeveredRelationship.new(local_account:, remote_account:, direction:, relationship_severance_event_id: @event_id)
      record.save!
      record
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

    def for_local_account(account_id)
      read { |db| SeveredRelationshipQueries::ForLocalAccount.call(db, local_account_id: account_id) }.map { |row| instantiate(row.attributes) }
    end

    def for_event(event_id)
      read { |db| SeveredRelationshipQueries::ForEvent.call(db, relationship_severance_event_id: event_id) }.map { |row| instantiate(row.attributes) }
    end

    def record_snapshots!(rows)
      return if rows.empty?

      write { |db| SeveredRelationshipQueries::InsertAll.call(db, rows: JSON.generate(rows), now: Time.current.floor(6)) }
    end

    def reassign_local_accounts!(old_account_id, new_account_id)
      reassign!(SeveredRelationshipQueries::LocalAccountRows, SeveredRelationshipQueries::ReassignLocalAccount, old_account_id, new_account_id)
    end

    def reassign_remote_accounts!(old_account_id, new_account_id)
      reassign!(SeveredRelationshipQueries::RemoteAccountRows, SeveredRelationshipQueries::ReassignRemoteAccount, old_account_id, new_account_id)
    end

    private

    def reassign!(ids_query, update_query, old_account_id, new_account_id)
      ids = read { |db| ids_query.call(db, account_id: old_account_id) }
      ids.each do |id|
        Account.translate_errors do
          Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db|
            update_query.call(db, id:, old_account_id:, new_account_id:, now: Time.current.floor(6))
          end
        end
      rescue Mastodon::Persistence::RecordNotUnique
        # Leave the duplicate snapshot for the other account's teardown.
        next
      end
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
  def relationship_severance_event = assigned_association(:relationship_severance_event) || RelationshipSeveranceEvent.lookup(relationship_severance_event_id)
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

  def destroy
    self.class.write { |db| SeveredRelationshipQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
end
