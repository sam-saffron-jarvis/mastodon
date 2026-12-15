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
      from_row(read { |db| AccountRelationshipSeveranceEventQueries::First.call(db) })
    end

    def find(id)
      lookup(id) || event_not_found!(id)
    end

    def lookup(id)
      id = Account.cast_id(id)
      return if id.nil?

      from_row(read { |db| AccountRelationshipSeveranceEventQueries::Find.call(db, id:) })
    end

    def for_account(account_id)
      read { |db| AccountRelationshipSeveranceEventQueries::ForAccount.call(db, account_id:) }.map { |row| from_row(row) }
    end

    def fetch_for_account!(account_id, id)
      event_id = Account.cast_id(id)
      row = read { |db| AccountRelationshipSeveranceEventQueries::FindForAccount.call(db, account_id:, id: event_id) } if event_id
      from_row(row) || event_not_found!(id)
    end

    def record_for_account!(account:, relationship_severance_event:)
      record = new(account:, relationship_severance_event:)
      record.save!
      record
    end

    private

    def from_row(row)
      return unless row

      event = instantiate(row.attributes)
      event.relationship_severance_event = RelationshipSeveranceEvent.instantiate(row.event_details)
      event
    end

    def event_not_found!(id)
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountRelationshipSeveranceEvent with 'id'=#{id.inspect}"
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
    assigned_association(:relationship_severance_event) || (RelationshipSeveranceEvent.lookup(relationship_severance_event_id) if relationship_severance_event_id)
  end
  def relationship_severance_event=(value)
    remember_association(:relationship_severance_event, value)
    self.relationship_severance_event_id = value&.id
  end

  def type = relationship_severance_event&.type
  def target_name = relationship_severance_event&.target_name
  def purged = relationship_severance_event&.purged
  def purged? = !!purged

  def following_export_rows
    export_rows(SeveredRelationship::DIRECTIONS.fetch('active'))
  end

  def followers_export_rows
    export_rows(SeveredRelationship::DIRECTIONS.fetch('passive'))
  end

  def identifier
    "#{target_name}-#{created_at.to_date.iso8601}"
  end

  def save(**options)
    persist_assigned_association(:account, :account_id)
    persist_assigned_association(:relationship_severance_event, :relationship_severance_event_id)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      row = self.class.write do |db|
        counts = SeveredRelationshipQueries::CountsForAccount.call(db, local_account_id: account_id, relationship_severance_event_id:)
        self.followers_count = counts.followers_count
        self.following_count = counts.following_count
        binds = attributes.symbolize_keys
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

  private

  def export_rows(direction)
    self.class.read do |db|
      SeveredRelationshipQueries::ExportForAccount.call(db, local_account_id: account_id, relationship_severance_event_id:, direction:)
    end
  end
end
