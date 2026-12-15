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
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  INSERT_LABEL = 'ModerationSuggestionQueries::Insert'.freeze
  UPDATE_LABEL = 'ModerationSuggestionQueries::Update'.freeze
  UPSERT_LABEL = 'ModerationSuggestionQueries::Upsert'.freeze
  DELETE_LABEL = 'ModerationSuggestionQueries::Delete'.freeze
  DELETE_BY_IDS_LABEL = 'ModerationSuggestionQueries::DeleteByIds'.freeze
  UPDATE_STATE_LABEL = 'ModerationSuggestionQueries::UpdateStateByIds'.freeze
  UPDATE_SUBSCRIPTION_LABEL = 'ModerationSuggestionQueries::UpdateSubscriptionByIds'.freeze

  STATES = { 'new' => 0, 'mailed' => 1, 'applied' => 2, 'dismissed' => 3 }.freeze
  STATE_NAMES = STATES.invert.freeze
  PENDING_STATES = STATES.values_at('new', 'mailed').freeze
  private_constant :PENDING_STATES

  ACTIONS = { 'retract' => -1, 'accept' => 0, 'reject' => 1, 'limit' => 2 }.freeze
  ACTION_NAMES = ACTIONS.invert.freeze
  TARGET_TYPES = { 'domain' => 0 }.freeze
  TARGET_TYPE_NAMES = TARGET_TYPES.invert.freeze

  attribute :id, :integer, limit: 8
  attribute :action, :integer
  attribute :state, :integer, default: 0
  attribute :target_key, :string
  attribute :target_type, :integer
  attribute :moderation_subscription_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :target_key, :moderation_subscription_id, presence: true
  validates :action, :target_type, presence: true

  class BatchEnumerator
    def initialize(collection)
      @collection = collection
    end

    def update_all(attributes = {})
      @collection.update_all(attributes)
    end

    def delete_all
      @collection.delete_all
    end
  end

  class Collection
    include Enumerable

    attr_accessor :merge_ids

    def initialize(conditions = {}, order_part: nil, limit_value: nil, offset_value: nil, distinct: false)
      @conditions = conditions.dup
      @order_part = order_part
      @limit_value = limit_value
      @offset_value = offset_value
      @distinct = distinct
    end

    def where(conditions = nil, **kwargs)
      conds = (conditions || {}).to_h.symbolize_keys.merge(kwargs)
      dup_collection.tap { |c| c.send(:apply_conditions, conds) }
    end

    def not(conditions = {})
      dup_collection.tap do |c|
        conditions.to_h.symbolize_keys.each do |key, value|
          case key
          when :target_key
            c.conditions[:exclude_target_keys] = Array(value).map(&:to_s)
          when :id
            c.conditions[:exclude_ids] = Array(value).map(&:to_i)
          else
            raise ArgumentError, "unsupported ModerationSuggestion not condition #{key.inspect}"
          end
        end
      end
    end

    def pending_review
      where(state: %w(new mailed))
    end

    def domain_target_type
      where(target_type: :domain)
    end

    def reorder(ordering = nil)
      dup_collection.tap do |c|
        if ordering.is_a?(Array)
          pairs = ordering.map { |h| h.to_h.symbolize_keys }
          if pairs.first&.keys == [:target_type]
            c.instance_variable_set(:@order_part, :order_target_asc)
          elsif pairs.first&.keys == [:id]
            c.instance_variable_set(:@order_part, pairs.first[:id].to_s.downcase == 'desc' ? :order_id_desc : :order_id_asc)
          end
        elsif ordering.is_a?(Hash)
          key, dir = ordering.first
          c.instance_variable_set(:@order_part, dir.to_s.downcase == 'desc' ? :order_id_desc : :order_id_asc)
        end
      end
    end

    def order(ordering = nil)
      reorder(ordering)
    end

    def distinct
      dup_collection.tap { |c| c.instance_variable_set(:@distinct, true) }
    end

    def limit(value)
      dup_collection.tap { |c| c.instance_variable_set(:@limit_value, value.to_i) }
    end

    def offset(value)
      dup_collection.tap { |c| c.instance_variable_set(:@offset_value, value.to_i) }
    end

    def includes(*) = self
    def preload(*) = self
    def references(*) = self

    def or(other)
      records = (to_a + (other.respond_to?(:to_a) ? other.to_a : Array(other))).uniq(&:id)
      Collection.new.load_static(records)
    end

    def in_batches(of: 1000)
      if block_given?
        to_a.each_slice(of.to_i) { |batch| yield Collection.new.load_static(batch) }
        return
      end
      BatchEnumerator.new(self)
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size.to_i) { |batch| yield batch }
    end

    def find(id)
      record = ModerationSuggestion.find(id)
      if @conditions.empty? || matches?(record)
        record
      else
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSuggestion with 'id'=#{id.inspect}"
      end
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSuggestion")
    end

    def exists?(conditions = nil)
      if conditions.is_a?(Hash)
        where(conditions).exists?
      elsif conditions.nil?
        !to_a.empty?
      else
        ModerationSuggestion.exists?(id: conditions)
      end
    end

    def update_all(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      ids = to_a.map(&:id)
      return 0 if ids.empty?

      if attrs.key?(:state)
        state_value = ModerationSuggestion.encode_state(attrs[:state])
        ModerationSuggestion.write(ModerationSuggestion::UPDATE_STATE_LABEL) do |db|
          ModerationSuggestionQueries::UpdateStateByIds.call(db, ids:, state: state_value)
        end
      end
      if attrs.key?(:moderation_subscription_id)
        ModerationSuggestion.write(ModerationSuggestion::UPDATE_SUBSCRIPTION_LABEL) do |db|
          ModerationSuggestionQueries::UpdateSubscriptionByIds.call(
            db, ids:, moderation_subscription_id: attrs[:moderation_subscription_id]&.to_i
          )
        end
      end
      ids.size
    end

    def delete_all
      ids = to_a.map(&:id)
      return 0 if ids.empty?

      ModerationSuggestion.write(ModerationSuggestion::DELETE_BY_IDS_LABEL) do |db|
        ModerationSuggestionQueries::DeleteByIds.call(db, ids:)
      end
      ids.size
    end
    alias destroy_all delete_all

    def to_a
      return @static if defined?(@static) && @static

      parts, binds = filter_parts_and_binds
      parts << @order_part if @order_part
      if @limit_value
        parts << :limit
        binds[:limit] = @limit_value
      end
      if @offset_value
        parts << :offset
        binds[:offset] = @offset_value
      end
      rows = ModerationSuggestion.read { |db| ModerationSuggestionQueries::Collection.variant(*parts).call(db, **binds) }
      rows.map { |row| ModerationSuggestion.from_row(row) }
    end
    alias to_ary to_a

    def load_static(records)
      @static = records
      self
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def any?(*args, &block) = to_a.any?(*args, &block)
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def pluck(*cols)
      rows = to_a.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
      @distinct ? rows.uniq : rows
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    def inspect = to_a.inspect

    attr_reader :conditions

    protected

    def dup_collection
      Collection.new(@conditions, order_part: @order_part, limit_value: @limit_value, offset_value: @offset_value, distinct: @distinct)
    end

    private

    def apply_conditions(conds)
      conds.each do |key, value|
        case key
        when :id then @conditions[:id] = value.to_i
        when :ids then @conditions[:ids] = Array(value).map(&:to_i)
        when :state
          values = Array(value).map { |v| ModerationSuggestion.encode_state(v) }
          if values.size == 1
            @conditions[:state] = values.first
          else
            @conditions[:states] = values
          end
        when :action
          values = Array(value).map { |v| ModerationSuggestion.encode_action(v) }
          if values.size == 1
            @conditions[:action] = values.first
          else
            @conditions[:actions] = values
          end
        when :target_type
          values = Array(value).map { |v| ModerationSuggestion.encode_target_type(v) }
          if values.size == 1
            @conditions[:target_type] = values.first
          else
            @conditions[:target_types] = values
          end
        when :target_key
          if value.is_a?(Array)
            @conditions.delete(:target_key)
            @conditions[:target_keys] = value.map(&:to_s)
          else
            @conditions[:target_key] = value.to_s
          end
        when :target_keys
          @conditions[:target_keys] = Array(value).map(&:to_s)
        when :moderation_subscription_id
          if value.nil?
            @conditions[:moderation_subscription_null] = true
          else
            @conditions[:moderation_subscription_id] = value.respond_to?(:id) ? value.id : value.to_i
          end
        when :moderation_subscription
          if value.nil?
            @conditions[:moderation_subscription_null] = true
          else
            @conditions[:moderation_subscription_id] = value.respond_to?(:id) ? value.id : value.to_i
          end
        else
          raise ArgumentError, "unsupported ModerationSuggestion condition #{key.inspect}"
        end
      end
    end

    def filter_parts_and_binds
      parts = []
      binds = {}
      conds = @conditions
      if conds.key?(:id)
        parts << :id
        binds[:id] = conds[:id].to_i
      end
      if conds.key?(:ids)
        parts << :ids
        binds[:ids] = Array(conds[:ids]).map(&:to_i)
      end
      if conds.key?(:state)
        parts << :state
        binds[:state] = conds[:state].to_i
      end
      if conds.key?(:states)
        parts << :states
        binds[:states] = Array(conds[:states]).map(&:to_i)
      end
      if conds.key?(:action)
        parts << :action
        binds[:action] = conds[:action].to_i
      end
      if conds.key?(:actions)
        parts << :actions
        binds[:actions] = Array(conds[:actions]).map(&:to_i)
      end
      if conds.key?(:target_type)
        parts << :target_type
        binds[:target_type] = conds[:target_type].to_i
      end
      if conds.key?(:target_types)
        parts << :target_types
        binds[:target_types] = Array(conds[:target_types]).map(&:to_i)
      end
      if conds.key?(:target_key)
        parts << :target_key
        binds[:target_key] = conds[:target_key].to_s
      end
      if conds.key?(:target_keys)
        parts << :target_keys
        binds[:target_keys] = Array(conds[:target_keys]).map(&:to_s)
      end
      if conds.key?(:exclude_target_keys)
        parts << :exclude_target_keys
        binds[:exclude_target_keys] = Array(conds[:exclude_target_keys]).map(&:to_s)
      end
      if conds.key?(:exclude_ids)
        parts << :exclude_ids
        binds[:exclude_ids] = Array(conds[:exclude_ids]).map(&:to_i)
      end
      if conds.key?(:moderation_subscription_id)
        parts << :moderation_subscription_id
        binds[:moderation_subscription_id] = conds[:moderation_subscription_id].to_i
      end
      parts << :moderation_subscription_null if conds[:moderation_subscription_null]
      [parts, binds]
    end

    def matches?(record)
      @conditions.all? do |key, value|
        case key
        when :id then record.id == value.to_i
        when :state then record.state_value == value.to_i
        when :states then Array(value).map(&:to_i).include?(record.state_value)
        when :action then record.action_value == value.to_i
        when :actions then Array(value).map(&:to_i).include?(record.action_value)
        when :target_type then record.target_type_value == value.to_i
        when :target_key then record.target_key == value.to_s
        when :moderation_subscription_id then record.moderation_subscription_id == value.to_i
        when :moderation_subscription_null then record.moderation_subscription_id.nil?
        else true
        end
      end
    end
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      attrs = attributes.to_h.transform_keys(&:to_s)
      record = new(attrs.slice(*attribute_names))
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      instantiate(row.to_h)
    end

    def read
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
    end

    def write(label)
      if Mastodon::QsqlRuntime.ar_free?
        Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: [label]) { |db| yield db }
      else
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
      end
    end

    def encode_state(value)
      return value if value.is_a?(Integer) && STATES.value?(value)
      return STATES[value.to_s] if STATES.key?(value.to_s)

      raise ArgumentError, "'#{value}' is not a valid state"
    end

    def encode_action(value)
      return value if value.is_a?(Integer) && ACTIONS.value?(value)
      return ACTIONS[value.to_s] if ACTIONS.key?(value.to_s)

      raise ArgumentError, "'#{value}' is not a valid action"
    end

    def encode_target_type(value)
      return value if value.is_a?(Integer) && TARGET_TYPES.value?(value)
      return TARGET_TYPES[value.to_s] if TARGET_TYPES.key?(value.to_s)

      raise ArgumentError, "'#{value}' is not a valid target_type"
    end

    def all = Collection.new
    alias unscoped all

    def none
      Collection.new.load_static([])
    end

    def where(conditions = nil, **kwargs)
      Collection.new.where(conditions || {}, **kwargs)
    end

    def where_not(conditions = {})
      all.not(conditions)
    end

    def pending_review
      Collection.new.pending_review
    end

    def domain_target_type
      Collection.new.domain_target_type
    end

    def review_groups
      read { |db| ModerationSuggestionQueries::ReviewTargets.call(db, pending_states: PENDING_STATES) }
        .map { |row| review_entry(row) }
        .group_by { |suggestion| [suggestion.target_type, suggestion.target_key] }
    end

    def pending_for_domain(domain)
      read do |db|
        ModerationSuggestionQueries::PendingForTarget.call(db, target_type: TARGET_TYPES.fetch('domain'), target_key: domain, pending_states: PENDING_STATES)
      end.map { |row| review_entry(row) }
    end

    def review_entry(row)
      from_row(row).tap do |suggestion|
        subscription = row.subscription && ModerationSubscription.instantiate(row.subscription)
        suggestion.preload_subscription(subscription)
      end
    end
    private :review_entry

    def find(id)
      row = read { |db| ModerationSuggestionQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSuggestion with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys.sort == %i[action target_key target_type]
        row = read do |db|
          ModerationSuggestionQueries::FindByTarget.call(
            db, target_type: encode_target_type(attrs[:target_type]), target_key: attrs[:target_key].to_s,
                action: encode_action(attrs[:action])
          )
        end
        return row ? from_row(row) : nil
      end
      where(attrs).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSuggestion")
    end

    def exists?(attributes = {})
      attributes.is_a?(Hash) ? where(attributes).exists? : where(id: attributes).exists?
    end

    def create(attributes = {})
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = {})
      record = new(attributes)
      record.save!
      record
    end

    def count
      read { |db| ModerationSuggestionQueries::Count.call(db) }
    end

    def upsert_all(rows, unique_by: nil)
      Array(rows).each do |row|
        attrs = row.to_h.symbolize_keys
        write(UPSERT_LABEL) do |db|
          ModerationSuggestionQueries::Upsert.call(
            db,
            action: encode_action(attrs[:action]),
            state: attrs.key?(:state) ? encode_state(attrs[:state]) : 0,
            target_key: attrs[:target_key].to_s,
            target_type: encode_target_type(attrs[:target_type]),
            moderation_subscription_id: attrs[:moderation_subscription_id],
            created_at: Time.now.utc,
            updated_at: Time.now.utc
          )
        end
      end
      []
    end

    def upsert(row, unique_by: nil)
      attrs = row.to_h.symbolize_keys
      result = write(UPSERT_LABEL) do |db|
        ModerationSuggestionQueries::Upsert.call(
          db,
          action: encode_action(attrs[:action]),
          state: attrs.key?(:state) ? encode_state(attrs[:state]) : 0,
          target_key: attrs[:target_key].to_s,
          target_type: encode_target_type(attrs[:target_type]),
          moderation_subscription_id: attrs[:moderation_subscription_id],
          created_at: Time.now.utc,
          updated_at: Time.now.utc
        )
      end
      from_row(result)
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def state_value
    self[:state].to_i
  end

  def state
    STATE_NAMES[state_value] || 'new'
  end

  def state=(value)
    self[:state] = self.class.encode_state(value)
  end

  STATES.each_key do |name|
    define_method(:"state_#{name}?") { state == name }
  end

  def action_value
    self[:action]
  end

  def action
    ACTION_NAMES[self[:action].to_i]
  end

  def action=(value)
    self[:action] = self.class.encode_action(value)
  end

  ACTIONS.each_key do |name|
    define_method(:"#{name}_action?") { action == name }
  end

  def target_type_value
    self[:target_type]
  end

  def target_type
    TARGET_TYPE_NAMES[self[:target_type].to_i]
  end

  def target_type=(value)
    self[:target_type] = self.class.encode_target_type(value)
  end

  TARGET_TYPES.each_key do |name|
    define_method(:"#{name}_target_type?") { target_type == name }
  end

  def moderation_subscription
    return @moderation_subscription if defined?(@moderation_subscription)

    @moderation_subscription = moderation_subscription_id && ModerationSubscription.find_by(id: moderation_subscription_id)
  end

  def preload_subscription(record)
    @moderation_subscription = record
    self
  end

  def moderation_subscription=(value)
    @moderation_subscription = value
    self.moderation_subscription_id = value&.id
  end

  def valid?(context = nil)
    normalize_target_key
    super
  end

  def save
    return false unless valid?

    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.now.utc
    row = if new_record?
            self.class.write(INSERT_LABEL) do |db|
              ModerationSuggestionQueries::Insert.call(
                db, action: action_value, state: state_value, target_key: target_key.to_s,
                    target_type: target_type_value, moderation_subscription_id:, created_at: now, updated_at: now
              )
            end
          else
            self.class.write(UPDATE_LABEL) do |db|
              ModerationSuggestionQueries::Update.call(
                db, id:, action: action_value, state: state_value, target_key: target_key.to_s,
                    target_type: target_type_value, moderation_subscription_id:, updated_at: now
              )
            end
          end
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSuggestion with 'id'=#{id.inspect}" unless row

    assign_row(row)
    self
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| ModerationSuggestionQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'ModerationSuggestion was not destroyed')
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

  def reload(*)
    row = self.class.read { |db| ModerationSuggestionQueries::Find.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSuggestion with 'id'=#{id.inspect}" unless row

    assign_row(row)
    self
  end

  def to_param
    id&.to_s
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def normalize_target_key
    return unless target_type == 'domain' && target_key.present?

    self.target_key = TagManager.instance.normalize_domain(target_key)
  rescue Addressable::URI::InvalidURIError
    nil
  end

  def mark_persisted!
    @new_record = false
  end

  def assign_row(row)
    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    @destroyed = false
  end
end
