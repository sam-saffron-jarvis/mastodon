# frozen_string_literal: true

# == Schema Information
#
# Table name: moderation_suggestions
#
#  id                         :bigint(8)        not null, primary key
#  action                     :integer          not null
#  state                      :integer          default("new"), not null
#  target_key                 :string           not null
#  target_type                :integer          not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  moderation_subscription_id :bigint(8)
#
class ModerationSuggestion
  include StatusGraph::Record

  STATES_MAP = { 0 => 'new', 1 => 'mailed', 2 => 'applied', 3 => 'dismissed' }.freeze
  STATE_CODES = STATES_MAP.invert.freeze
  ACTIONS_MAP = { -1 => 'retract', 0 => 'accept', 1 => 'reject', 2 => 'limit' }.freeze
  ACTION_CODES = ACTIONS_MAP.invert.freeze
  TARGET_TYPES_MAP = { 0 => 'domain' }.freeze
  TARGET_TYPE_CODES = TARGET_TYPES_MAP.invert.freeze

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :action, I
  attribute :state, I
  attribute :target_key, S
  attribute :target_type, I
  attribute :created_at, T
  attribute :updated_at, T
  attribute :moderation_subscription_id, I

  validates :action, presence: true
  validates :state, presence: true
  validates :target_key, presence: true
  validates :target_type, presence: true

  class << self
    def table_name = 'moderation_suggestions'
    def primary_key = 'id'
    def column_names = %w(id action state target_key target_type created_at updated_at moderation_subscription_id)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil

    def state_code(value) = value.nil? ? nil : (value.is_a?(Integer) ? value : STATE_CODES[value.to_s])
    def action_code(value) = value.nil? ? nil : (value.is_a?(Integer) ? value : ACTION_CODES[value.to_s])
    def target_type_code(value) = value.nil? ? nil : (value.is_a?(Integer) ? value : TARGET_TYPE_CODES[value.to_s])

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, action: row.action, state: row.state, target_key: row.target_key,
        target_type: row.target_type, created_at: row.created_at,
        updated_at: row.updated_at,
        moderation_subscription_id: row.moderation_subscription_id
      )
    end

    def all
      Collection.new
    end

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def none
      Collection.new.tap(&:none!)
    end

    def pending_review
      where(state: %w(new mailed))
    end

    def domain_target_type
      where(target_type: 'domain')
    end

    def accept_action
      where(action: 'accept')
    end

    def reject_action
      where(action: 'reject')
    end

    def limit_action
      where(action: 'limit')
    end

    def find(id)
      cast = cast_id(id)
      row = (read { |db| ModerationSuggestionQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise ActiveRecord::RecordNotFound, "Couldn't find ModerationSuggestion with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      where((attributes || {}).merge(keywords)).first
    end

    def count
      read { |db| ModerationSuggestionQueries::Count.call(db, **Collection.empty_binds) }
    end

    def exists?(attributes = nil, **keywords)
      attributes || keywords.present? ? where((attributes || {}).merge(keywords)).exists? : !count.zero?
    end

    def pluck(*columns)
      all.pluck(*columns)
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

    def upsert_all(rows, unique_by: nil)
      now = Time.current.floor(6)
      Array(rows).each do |attrs|
        attrs = attrs.to_h.symbolize_keys
        attrs[:target_key] = TagManager.instance.normalize_domain(attrs[:target_key]) if attrs[:target_key] && target_type_code(attrs.fetch(:target_type, 'domain')) == 0
        write do |db|
          ModerationSuggestionQueries::Upsert.call(
            db,
            action: action_code(attrs[:action]),
            state: state_code(attrs[:state] || 'new'),
            target_key: attrs[:target_key],
            target_type: target_type_code(attrs.fetch(:target_type, 'domain')),
            moderation_subscription_id: attrs[:moderation_subscription_id],
            created_at: attrs[:created_at] || now,
            updated_at: attrs[:updated_at] || now
          )
        end
      end
      rows
    end

    def upsert(attrs, unique_by: nil)
      upsert_all([attrs], unique_by: unique_by)
    end
  end

  class Collection
    include Enumerable

    def self.empty_binds
      {
        target_types: [], target_keys: [], excluded_target_keys: [],
        actions: [], states: [], excluded_states: [],
        moderation_subscription_id: nil, moderation_subscription_null: false,
        excluded_ids: []
      }
    end

    def initialize(filters = nil, excluded = nil, options = nil)
      @filters = filters || {}
      @excluded = excluded || {}
      @options = options || {}
      @loaded = nil
      @alternates = []
      @none = false
    end

    def none!
      @none = true
      @loaded = []
      self
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :target_type
          @filters[:target_types] = Array(value).map { |v| ModerationSuggestion.target_type_code(v) }
        when :target_key
          @filters[:target_keys] = Array(value).map(&:to_s)
        when :action
          @filters[:actions] = Array(value).map { |v| ModerationSuggestion.action_code(v) }
        when :state
          @filters[:states] = Array(value).map { |v| ModerationSuggestion.state_code(v) }
        when :moderation_subscription_id, :moderation_subscription
          if value.nil?
            @filters[:moderation_subscription_null] = true
          else
            @filters[:moderation_subscription_id] = value.respond_to?(:id) ? value.id : value
            @filters[:moderation_subscription_null] = false
          end
        when :id
          @filters[:id] = value
        else
          raise ArgumentError, "Unsupported ModerationSuggestion condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      apply_where((attributes || {}).merge(keywords))
    end

    def not(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      attrs.each do |key, value|
        case key
        when :target_key
          @excluded[:target_keys] = Array(value).map(&:to_s)
        when :action
          @excluded[:actions] = Array(value).map { |v| ModerationSuggestion.action_code(v) }
        when :state
          @excluded[:states] = Array(value).map { |v| ModerationSuggestion.state_code(v) }
        when :id
          @excluded[:ids] = Array(value).map(&:to_i)
        when :moderation_subscription_id
          @excluded[:subscription_ids] = Array(value).map(&:to_i)
        else
          raise ArgumentError, "Unsupported ModerationSuggestion negation: #{key}"
        end
      end
      @loaded = nil
      self
    end
    alias where_not not

    def joins(*)
      self
    end
    alias includes joins
    alias references joins
    alias preload joins
    alias distinct joins

    def pending_review = apply_where(state: %w(new mailed))
    def domain_target_type = apply_where(target_type: 'domain')
    def accept_action = apply_where(action: 'accept')
    def reject_action = apply_where(action: 'reject')
    def limit_action = apply_where(action: 'limit')

    def or(other)
      copy = dup
      copy.instance_variable_set(:@alternates, @alternates + [other])
      copy.instance_variable_set(:@loaded, nil)
      copy
    end

    def reorder(ordering)
      copy = dup
      copy.instance_variable_set(:@order, ordering)
      copy.instance_variable_set(:@loaded, nil)
      copy
    end
    alias order reorder

    def to_a
      return [] if @none
      return @loaded if @loaded && @alternates.empty?

      list = @loaded || load_rows
      @alternates.each do |other|
        list = list + other.to_a.reject { |record| list.any? { |existing| existing.id == record.id } }
      end
      list = list.uniq(&:id)
      if (ordering = @order)
        specs = ordering.is_a?(Array) ? ordering : [ordering]
        list = list.sort do |left, right|
          cmp = 0
          specs.each do |spec|
            field, direction = spec.is_a?(Hash) ? spec.first : [spec, :asc]
            cmp = left.public_send(field).to_s <=> right.public_send(field).to_s
            cmp = -cmp if direction.to_s == 'desc'
            break unless cmp.zero?
          end
          cmp
        end
      end
      @loaded = list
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
    def select(&block) = to_a.select(&block)
    def group_by(&block) = to_a.group_by(&block)
    def find_each(&block) = to_a.each(&block)
    def find_by(attributes = nil, **keywords) = where((attributes || {}).merge(keywords)).first
    def find(id)
      where(id: id).first || raise(ActiveRecord::RecordNotFound, "Couldn't find ModerationSuggestion with 'id'=#{id.inspect}")
    end
    def pluck(*columns)
      values = to_a.map { |record| columns.map { |column| record.public_send(column) } }
      columns.size == 1 ? values.map(&:first) : values
    end
    def exists?
      return false if @none

      !ModerationSuggestion.read { |db| ModerationSuggestionQueries::Count.call(db, **query_binds) }.zero?
    end
    def delete_all
      return [] if @none

      ModerationSuggestion.write { |db| ModerationSuggestionQueries::DeleteWhere.call(db, **query_binds) }
      @alternates.each(&:delete_all)
      @loaded = []
      self
    end
    def destroy_all
      to_a.each(&:destroy)
      self
    end
    def update_all(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      to_a.each do |record|
        attrs.each { |key, value| record.public_send(:"#{key}=", value) }
        record.save!(validate: false)
      end
      to_a.size
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def load_rows
      rows = ModerationSuggestion.read { |db| ModerationSuggestionQueries::Rows.call(db, **query_binds) }
      rows.map { |row| ModerationSuggestion.from_row(row) }
    end

    def query_binds
      {
        target_types: @filters[:target_types] || [],
        target_keys: @filters[:target_keys] || [],
        excluded_target_keys: @excluded[:target_keys] || [],
        actions: @filters[:actions] || [],
        states: @filters[:states] || [],
        excluded_states: @excluded[:states] || [],
        moderation_subscription_id: @filters[:moderation_subscription_id]&.to_i,
        moderation_subscription_null: !!@filters[:moderation_subscription_null],
        excluded_ids: @excluded[:ids] || [],
      }
    end

    def dup
      copy = self.class.new(@filters.dup, @excluded.dup, @options.dup)
      copy.instance_variable_set(:@order, @order)
      copy.instance_variable_set(:@alternates, @alternates.dup)
      copy.instance_variable_set(:@none, @none)
      copy
    end
  end

  attr_writer :moderation_subscription

  def initialize(attributes = nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    action = attrs.delete('action')
    state = attrs.delete('state')
    target_type = attrs.delete('target_type')
    super(attrs)
    self.action = action unless action.nil?
    self.state = state unless state.nil?
    self.target_type = target_type unless target_type.nil?
  end

  def action
    ACTIONS_MAP[@action_code]
  end

  def action=(value)
    @action_code = ModerationSuggestion.action_code(value)
  end

  def state
    STATES_MAP[@state_code]
  end

  def state=(value)
    @state_code = ModerationSuggestion.state_code(value)
  end

  STATES_MAP.each do |code, name|
    define_method(:"state_#{name}?") { @state_code == code }
  end

  ACTIONS_MAP.each do |code, name|
    define_method(:"#{name}_action?") { @action_code == code }
  end

  def target_type
    TARGET_TYPES_MAP[@target_type_code]
  end

  def target_type=(value)
    @target_type_code = ModerationSuggestion.target_type_code(value)
  end

  def domain_target_type? = target_type == 'domain'

  def moderation_subscription
    return @moderation_subscription if defined?(@moderation_subscription) && @moderation_subscription
    return nil if moderation_subscription_id.nil?

    @moderation_subscription = ModerationSubscription.find_by(id: moderation_subscription_id)
  end

  def moderation_subscription=(value)
    @moderation_subscription = value
    self.moderation_subscription_id = value&.id
  end

  def valid?(context = nil)
    normalize_target_key
    super
  end

  def save(validate: true)
    normalize_target_key
    return false if validate && !valid?

    state_code = @state_code || 0
    @state_code = state_code
    @new_record || id.nil? ? insert_record : update_record
    true
  end

  def save!(validate: true)
    raise ActiveRecord::RecordInvalid, self unless save(validate: validate)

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

  def mark_as_applied!
    update!(state: :applied)
    ModerationSuggestion.where(target_type: target_type, target_key: target_key).where.not(id: id).update_all(state: :dismissed)
  end

  def to_domain_allow
    raise ArgumentError unless target_type == 'domain' && action == 'accept'

    NativeDomainAllow::Candidate.new(domain: target_key, moderation_subscription_id: moderation_subscription_id)
  end

  def to_domain_block
    raise ArgumentError unless target_type == 'domain' && %w(limit reject).include?(action)

    DomainBlock.new(domain: target_key, moderation_subscription_id: moderation_subscription_id, severity: action == 'reject' ? :suspend : :silence)
  end

  def destroy
    if persisted?
      self.class.write { |db| ModerationSuggestionQueries::Delete.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| ModerationSuggestionQueries::Find.call(db, id: id) }
    raise ActiveRecord::RecordNotFound, "Couldn't find ModerationSuggestion with 'id'=#{id.inspect}" unless row

    assign_row(row)
    mark_persisted
    self
  end

  private

  def normalize_target_key
    return unless target_type == 'domain' && target_key.present?

    self.target_key = TagManager.instance.normalize_domain(target_key)
  end

  def assign_row(row)
    self.id = row.id
    self.action = row.action
    self.state = row.state
    self.target_key = row.target_key
    self.target_type = row.target_type
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.moderation_subscription_id = row.moderation_subscription_id
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at = now
    row = self.class.write do |db|
      ModerationSuggestionQueries::Insert.call(
        db, action: @action_code, state: @state_code, target_key: target_key,
            target_type: @target_type_code,
            moderation_subscription_id: moderation_subscription_id,
            created_at: created_at, updated_at: updated_at
      )
    end
    assign_row(row)
    mark_persisted
    self
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      ModerationSuggestionQueries::Update.call(
        db, id: id, action: @action_code, state: @state_code,
            target_key: target_key, target_type: @target_type_code,
            moderation_subscription_id: moderation_subscription_id,
            updated_at: updated_at
      )
    end
    assign_row(row) if row
    self
  end
end
