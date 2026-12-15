# frozen_string_literal: true

class RelationshipSeveranceEvent
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes

  TYPES = { 'domain_block' => 0, 'user_domain_block' => 1, 'account_suspension' => 2 }.freeze
  COLUMN_NAMES = %w(id purged target_name type created_at updated_at).freeze
  NOTIFICATION_BATCH_SIZE = 1_000

  attribute :id, :integer, limit: 8
  attribute :purged, :boolean, default: false
  attribute :target_name, :string
  attribute :type, :integer
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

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

    def lookup(id)
      id = Account.cast_id(id)
      return if id.nil?

      row = read { |db| RelationshipSeveranceEventQueries::Find.call(db, id:) }
      instantiate(row.attributes) if row
    end

    def mark_domain_purged!(domain)
      write do |db|
        RelationshipSeveranceEventQueries::MarkDomainPurged.call(db, domain:, types: TYPES.values_at('domain_block', 'user_domain_block'))
      end
    end

    def record_domain_block!(domain, initiated_by_account:)
      record = new(type: initiated_by_account ? :user_domain_block : :domain_block, target_name: domain)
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
    SeveredRelationship::Collection.new(id)
  end

  def affected_local_accounts
    self.class.read { |db| RelationshipSeveranceEventQueries::AffectedAccounts.call(db, event_id: id) }
        .map { |row| Account.instantiate(row.account_attributes) }
  end

  def each_affected_account_id_batch
    after_id = nil
    loop do
      ids = self.class.read do |db|
        if after_id
          RelationshipSeveranceEventQueries::AffectedAccountIds.variant(:after).call(db, event_id: id, limit: NOTIFICATION_BATCH_SIZE, after_id:)
        else
          RelationshipSeveranceEventQueries::AffectedAccountIds.call(db, event_id: id, limit: NOTIFICATION_BATCH_SIZE)
        end
      end
      break if ids.empty?

      yield ids
      break if ids.size < NOTIFICATION_BATCH_SIZE

      after_id = ids.last
    end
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
    direction = SeveredRelationship::DIRECTIONS.fetch(active ? 'active' : 'passive')
    rows = follows.map do |follow|
      {
        local_account_id: active ? follow.account_id : follow.target_account_id,
        remote_account_id: active ? follow.target_account_id : follow.account_id,
        show_reblogs: follow.show_reblogs,
        notify: follow.notify,
        languages: follow.languages,
        relationship_severance_event_id: id,
        direction: direction,
      }
    end
    SeveredRelationship.record_snapshots!(rows)
  end
end
