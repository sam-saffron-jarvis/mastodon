# frozen_string_literal: true

# == Schema Information
#
# Table name: moderation_subscriptions
#
#  id                     :bigint(8)        not null, primary key
#  apply_automatically    :boolean          default(FALSE), not null
#  last_synced_at         :datetime
#  list_action            :integer
#  name                   :string
#  override_unattributed  :boolean          default(FALSE), not null
#  preserve_relationships :boolean          default(TRUE), not null
#  priority               :integer
#  retract_automatically  :boolean          default(TRUE), not null
#  type                   :integer          not null
#  url                    :string           not null
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#
class ModerationSubscription
  include StatusGraph::Record

  DOMAIN_BLOCK_SEVERITY_TO_ACTION = {
    'suspend' => 'reject',
    'silence' => 'limit',
  }.freeze

  PRIORITY_LIMIT = (2**31) - 1

  TYPES = { 0 => 'csv_list', 1 => 'json' }.freeze
  TYPE_CODES = TYPES.invert.freeze
  LIST_ACTIONS = { 0 => 'accept', 1 => 'reject' }.freeze
  LIST_ACTION_CODES = LIST_ACTIONS.invert.freeze

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new
  B = ActiveModel::Type::Boolean.new
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :apply_automatically, B, default: false
  attribute :last_synced_at, T
  attribute :list_action, I
  attribute :name, S
  attribute :override_unattributed, B, default: false
  attribute :preserve_relationships, B, default: true
  attribute :priority, I
  attribute :retract_automatically, B, default: true
  attribute :type, I
  attribute :url, S
  attribute :created_at, T
  attribute :updated_at, T

  validates :name, presence: true
  validates :url, presence: true, url: true
  validate :priority_is_valid

  class << self
    def table_name = 'moderation_subscriptions'
    def primary_key = 'id'
    def column_names = %w(id apply_automatically last_synced_at list_action name override_unattributed preserve_relationships priority retract_automatically type url created_at updated_at)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, apply_automatically: row.apply_automatically,
        last_synced_at: row.last_synced_at, list_action: row.list_action,
        name: row.name, override_unattributed: row.override_unattributed,
        preserve_relationships: row.preserve_relationships, priority: row.priority,
        retract_automatically: row.retract_automatically, type: row.type,
        url: row.url, created_at: row.created_at, updated_at: row.updated_at
      )
    end

    def type_code(value) = value.nil? ? nil : (value.is_a?(Integer) ? value : TYPE_CODES[value.to_s])
    def action_code(value) = value.nil? ? nil : (value.is_a?(Integer) ? value : LIST_ACTION_CODES[value.to_s])

    def all
      Collection.new
    end

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def order(ordering)
      all.order(ordering)
    end

    def find(id)
      cast = cast_id(id)
      row = (read { |db| ModerationSubscriptionQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise ActiveRecord::RecordNotFound, "Couldn't find ModerationSubscription with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      where((attributes || {}).merge(keywords)).first
    end

    def count
      read { |db| ModerationSubscriptionQueries::Count.call(db) }
    end

    def create(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save!
      record
    end

    def transaction(&block)
      translate_errors { Qsql.source.transaction(connection_owner: ApplicationRecord, &block) }
    end
  end

  class Collection
    include Enumerable

    def initialize(filters = {}, order_spec = nil)
      @filters = filters
      @order_spec = order_spec
      @loaded = nil
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :id, :name, :type
          @filters[key] = value
        else
          raise ArgumentError, "Unsupported ModerationSubscription condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      apply_where((attributes || {}).merge(keywords))
    end

    def order(ordering)
      copy = dup
      copy.instance_variable_set(:@order_spec, ordering)
      copy.instance_variable_set(:@loaded, nil)
      copy
    end
    alias reorder order

    def to_a
      @loaded ||= begin
        rows = ModerationSubscription.read { |db| ModerationSubscriptionQueries::Rows.call(db) }
        list = rows.map { |row| ModerationSubscription.from_row(row) }
        list = list.select { |record| record.id == @filters[:id].to_i } if @filters.key?(:id)
        list = list.select { |record| record.name == @filters[:name] } if @filters.key?(:name)
        list = list.select { |record| record.type == ModerationSubscription::TYPES[ModerationSubscription.type_code(@filters[:type])] } if @filters.key?(:type)
        if @order_spec
          field, direction = @order_spec.is_a?(Hash) ? @order_spec.first : [:priority, @order_spec]
          list = list.sort_by { |record| record.public_send(field).nil? ? [0, 0] : [1, record.public_send(field)] }
          list.reverse! if direction.to_s == 'desc'
        end
        list
      end
    end
    alias to_ary to_a

    def each(&block) = block ? to_a.each(&block) : to_a.each
    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first = to_a.first
    def last = to_a.last
    def map(&block) = to_a.map(&block)
    def find_each(&block) = to_a.each(&block)
    def find(id)
      where(id: id).first || raise(ActiveRecord::RecordNotFound, "Couldn't find ModerationSubscription with 'id'=#{id.inspect}")
    end
    def find_by(attributes = nil, **keywords) = where((attributes || {}).merge(keywords)).first
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def dup
      self.class.new(@filters.dup, @order_spec)
    end
  end

  def initialize(attributes = nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    type = attrs.delete('type')
    list_action = attrs.delete('list_action')
    super(attrs)
    self.type = type unless type.nil?
    self.list_action = list_action unless list_action.nil?
  end

  def type
    TYPES[@type_code]
  end

  def type=(value)
    @type_code = ModerationSubscription.type_code(value)
  end

  def csv_list? = type == 'csv_list'
  def json? = type == 'json'

  def list_action
    LIST_ACTIONS[@list_action_code]
  end

  def list_action=(value)
    @list_action_code = ModerationSubscription.action_code(value)
  end

  def accept_action? = list_action == 'accept'
  def reject_action? = list_action == 'reject'

  def apply_automatically? = !!apply_automatically
  def preserve_relationships? = !!preserve_relationships
  def override_unattributed? = !!override_unattributed
  def retract_automatically? = !!retract_automatically

  def advisories
    ModerationSubscriptionAdvisory.where(moderation_subscription_id: id)
  end

  def suggestions
    ModerationSuggestion.where(moderation_subscription_id: id)
  end

  def to_log_human_identifier
    name
  end

  def to_param
    id&.to_s
  end

  def apply_conditions
    if apply_automatically?
      preserve_relationships? ? :safely : :always
    else
      :never
    end
  end

  def apply_conditions=(conditions)
    case conditions.to_s
    when 'never'
      self.apply_automatically = false
    when 'always'
      self.apply_automatically = true
      self.preserve_relationships = false
    when 'safely'
      self.apply_automatically = true
      self.preserve_relationships = true
    else
      raise ArgumentError
    end
  end

  def touch(column = :updated_at)
    now = Time.current.floor(6)
    self.class.write do |db|
      ModerationSubscriptionQueries::Touch.call(db, now: now, id: id)
    end
    public_send(:"#{column}=", now) if respond_to?(:"#{column}=")
    self.updated_at = now
    true
  end

  def save(validate: true)
    return false if validate && !valid?

    @new_record ? insert_record : update_record
    true
  end

  def save!
    raise ActiveRecord::RecordInvalid, self unless save

    true
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    assign_attributes(attributes)
    save!
    self
  end

  def destroy
    if persisted?
      ModerationSubscriptionAdvisory.write { |db| ModerationSubscriptionAdvisoryQueries::DeleteForSubscription.call(db, moderation_subscription_id: id) }
      ModerationSuggestion.write { |db| ModerationSuggestionQueries::DeleteForSubscription.call(db, moderation_subscription_id: id) }
      self.class.write { |db| ModerationSubscriptionQueries::Delete.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| ModerationSubscriptionQueries::Find.call(db, id: id) }
    raise ActiveRecord::RecordNotFound, "Couldn't find ModerationSubscription with 'id'=#{id.inspect}" unless row

    assign_row(row)
    mark_persisted
    self
  end

  private

  def priority_is_valid
    if priority.nil?
      errors.add(:priority, :blank)
    elsif !priority.is_a?(Integer) || priority < -PRIORITY_LIMIT || priority > PRIORITY_LIMIT
      errors.add(:priority, :not_a_number)
    end
  end

  def assign_row(row)
    self.id = row.id
    self.apply_automatically = row.apply_automatically
    self.last_synced_at = row.last_synced_at
    self.list_action = row.list_action
    self.name = row.name
    self.override_unattributed = row.override_unattributed
    self.preserve_relationships = row.preserve_relationships
    self.priority = row.priority
    self.retract_automatically = row.retract_automatically
    self.type = row.type
    self.url = row.url
    self.created_at = row.created_at
    self.updated_at = row.updated_at
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at = now
    row = self.class.write do |db|
      ModerationSubscriptionQueries::Insert.call(
        db, apply_automatically: apply_automatically?, last_synced_at: last_synced_at,
            list_action: @list_action_code, name: name,
            override_unattributed: override_unattributed?,
            preserve_relationships: preserve_relationships?, priority: priority,
            retract_automatically: retract_automatically?, type: @type_code,
            url: url, created_at: created_at, updated_at: updated_at
      )
    end
    assign_row(row)
    mark_persisted
    self
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      ModerationSubscriptionQueries::Update.call(
        db, id: id, apply_automatically: apply_automatically?,
            last_synced_at: last_synced_at, list_action: @list_action_code,
            name: name, override_unattributed: override_unattributed?,
            preserve_relationships: preserve_relationships?, priority: priority,
            retract_automatically: retract_automatically?, type: @type_code,
            url: url, updated_at: updated_at
      )
    end
    assign_row(row) if row
    self
  end
end
