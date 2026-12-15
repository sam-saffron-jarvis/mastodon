# frozen_string_literal: true

# == Schema Information
#
# Table name: moderation_subscription_advisories
#
#  id                         :bigint(8)        not null, primary key
#  action                     :integer          not null
#  target_key                 :string           not null
#  target_type                :integer          not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  moderation_subscription_id :bigint(8)        not null
#
class ModerationSubscriptionAdvisory
  include StatusGraph::Record

  ACTIONS_MAP = { 0 => 'accept', 1 => 'reject', 2 => 'limit' }.freeze
  ACTIONS = ACTIONS_MAP.values.freeze
  ACTION_CODES = ACTIONS_MAP.invert.freeze
  TARGET_TYPES_MAP = { 0 => 'domain' }.freeze
  TARGET_TYPES = TARGET_TYPES_MAP.values.freeze
  TARGET_TYPE_CODES = TARGET_TYPES_MAP.invert.freeze

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :action, I
  attribute :target_key, S
  attribute :target_type, I
  attribute :created_at, T
  attribute :updated_at, T
  attribute :moderation_subscription_id, I

  validates :action, presence: true
  validates :target_key, presence: true
  validates :target_type, presence: true

  class << self
    def table_name = 'moderation_subscription_advisories'
    def primary_key = 'id'
    def column_names = %w(id action target_key target_type created_at updated_at moderation_subscription_id)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil

    def action_code(value) = value.nil? ? nil : (value.is_a?(Integer) ? value : ACTION_CODES[value.to_s])
    def target_type_code(value) = value.nil? ? nil : (value.is_a?(Integer) ? value : TARGET_TYPE_CODES[value.to_s])

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, action: row.action, target_key: row.target_key,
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

    def for_review_targets(targets)
      return [] if targets.empty?

      target_types, target_keys = targets.uniq.transpose
      rows = read { |db| ModerationSubscriptionAdvisoryQueries::ForReviewTargets.call(db, target_types: target_types.map { |type| target_type_code(type) }, target_keys:) }
      rows.map do |row|
        from_row(row).tap { |advisory| advisory.moderation_subscription = ModerationSubscription.instantiate(row.subscription) }
      end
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

    def conflicting_advisories(advisory)
      subscription = advisory.moderation_subscription
      priority = subscription&.priority
      Collection.new.tap do |c|
        c.apply_where(target_type: advisory.target_type, target_key: advisory.target_key)
        c.apply_where(moderation_subscription_id: subscription.id) if subscription
        c.exclude_subscription!(subscription.id) if subscription
        c.exclude_action!(advisory.action)
        c.priority_at_most!(priority) unless priority.nil?
      end
    end

    def superseding_advisories(advisory)
      subscription = advisory.moderation_subscription
      priority = subscription&.priority
      Collection.new.tap do |c|
        c.apply_where(
          target_type: advisory.target_type,
          target_key: advisory.target_key,
          action: advisory.action
        )
        c.priority_below!(priority) unless priority.nil?
      end
    end

    def find(id)
      cast = cast_id(id)
      row = (read { |db| ModerationSubscriptionAdvisoryQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSubscriptionAdvisory with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      where((attributes || {}).merge(keywords)).first
    end

    def count
      all.count
    end

    def exists?(attributes = nil, **keywords)
      attributes || keywords.present? ? where((attributes || {}).merge(keywords)).exists? : all.exists?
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
        ensure_target_key_normalized!(attrs)
        write do |db|
          ModerationSubscriptionAdvisoryQueries::Upsert.call(
            db,
            action: action_code(attrs[:action]), target_key: attrs[:target_key],
            target_type: target_type_code(attrs.fetch(:target_type, 'domain')),
            moderation_subscription_id: attrs[:moderation_subscription_id],
            created_at: attrs[:created_at] || now, updated_at: attrs[:updated_at] || now
          )
        end
      end
      rows
    end

    def ensure_target_key_normalized!(attrs)
      return unless target_type_code(attrs.fetch(:target_type, 'domain')) == 0 && attrs[:target_key]

      attrs[:target_key] = TagManager.instance.normalize_domain(attrs[:target_key])
    end
  end

  class Collection
    include Enumerable

    def initialize(filters = nil, excluded = nil, options = nil)
      @filters = filters || {}
      @excluded = excluded || {}
      @options = options || {}
      @loaded = nil
      @alternates = []
      @none = false
    end

    def create!(attributes = {})
      owner = @filters.fetch(:moderation_subscription_id)
      record = ModerationSubscriptionAdvisory.create!(attributes.merge(moderation_subscription_id: owner))
      @loaded = nil
      record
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
          @filters[:target_types] = Array(value).map { |v| ModerationSubscriptionAdvisory.target_type_code(v) }
        when :target_key
          @filters[:target_keys] = Array(value).map(&:to_s)
        when :action
          @filters[:actions] = Array(value).map { |v| ModerationSubscriptionAdvisory.action_code(v) }
        when :moderation_subscription_id, :moderation_subscription
          @filters[:moderation_subscription_id] = value.respond_to?(:id) ? value.id : value
        when :id
          @filters[:id] = value
        else
          raise ArgumentError, "Unsupported ModerationSubscriptionAdvisory condition: #{key}"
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
          @excluded[:actions] = Array(value).map { |v| ModerationSubscriptionAdvisory.action_code(v) }
        when :id
          @excluded[:ids] = Array(value).map(&:to_i)
        when :moderation_subscription_id
          @excluded[:subscription_id] = value.respond_to?(:id) ? value.id : value
        else
          raise ArgumentError, "Unsupported ModerationSubscriptionAdvisory negation: #{key}"
        end
      end
      @loaded = nil
      self
    end
    alias where_not not

    def exclude_target_keys!(keys)
      @excluded[:target_keys] = Array(keys).map(&:to_s)
      @loaded = nil
      self
    end

    def exclude_action!(action)
      @excluded[:actions] = [ModerationSubscriptionAdvisory.action_code(action)]
      @loaded = nil
      self
    end

    def exclude_subscription!(id)
      @excluded[:subscription_id] = id
      @loaded = nil
      self
    end

    def priority_at_most!(priority)
      @filters[:priority_lte] = priority
      @loaded = nil
      self
    end

    def priority_below!(priority)
      @filters[:priority_lt] = priority
      @loaded = nil
      self
    end

    def joins(*)
      self
    end
    alias includes joins
    alias references joins
    alias preload joins
    alias by_subscription_priority joins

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

    def order(ordering)
      copy = dup
      copy.instance_variable_set(:@order, ordering)
      copy.instance_variable_set(:@loaded, nil)
      copy
    end
    alias reorder order

    def to_a
      return [] if @none
      return @loaded if @loaded && @alternates.empty?

      list = @loaded || load_rows
      @alternates.each do |other|
        list = list + other.to_a.reject { |record| list.any? { |existing| existing.id == record.id } }
      end
      list = list.uniq(&:id)
      if (ordering = @order)
        field, direction = ordering.is_a?(Hash) ? ordering.first : [:id, ordering]
        list = list.sort_by { |record| record.public_send(field).to_s }
        list.reverse! if direction.to_s == 'desc'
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
      where(id: id).first || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSubscriptionAdvisory with 'id'=#{id.inspect}")
    end
    def pluck(*columns)
      values = to_a.map { |record| columns.map { |column| record.public_send(column) } }
      columns.size == 1 ? values.map(&:first) : values
    end
    def exists?
      return false if @none

      binds = query_binds
      !ModerationSubscriptionAdvisory.read { |db| ModerationSubscriptionAdvisoryQueries::Exists.call(db, **binds) }.nil?
    end
    def page(number)
      per = defined?(Kaminari) ? Kaminari.config.default_per_page : 25
      Kaminari.paginate_array(to_a, total_count: to_a.size).page(number).per(per)
    end
    def delete_all
      return [] if @none

      ModerationSubscriptionAdvisory.write do |db|
        ModerationSubscriptionAdvisoryQueries::DeleteWhere.call(db, **query_binds)
      end
      @alternates.each(&:delete_all)
      @loaded = []
      self
    end
    def destroy_all
      to_a.each(&:destroy)
      self
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def load_rows
      rows = ModerationSubscriptionAdvisory.read { |db| ModerationSubscriptionAdvisoryQueries::Rows.call(db, **query_binds) }
      rows.map { |row| ModerationSubscriptionAdvisory.from_row(row) }
    end

    def query_binds
      {
        target_types: @filters[:target_types] || [],
        target_keys: @filters[:target_keys] || [],
        actions: @filters[:actions] || [],
        moderation_subscription_id: @filters[:moderation_subscription_id]&.to_i,
        exclude_subscription_id: @excluded[:subscription_id]&.to_i,
        excluded_target_keys: @excluded[:target_keys] || [],
        excluded_actions: @excluded[:actions] || [],
        priority_lte: @filters[:priority_lte],
        priority_lt: @filters[:priority_lt],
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

  def initialize(attributes = nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    action = attrs.delete('action')
    target_type = attrs.delete('target_type')
    super(attrs)
    self.action = action unless action.nil?
    self.target_type = target_type unless target_type.nil?
  end

  def action
    ACTIONS_MAP[@action_code]
  end

  def action=(value)
    @action_code = ModerationSubscriptionAdvisory.action_code(value)
  end

  def target_type
    TARGET_TYPES_MAP[@target_type_code]
  end

  def target_type=(value)
    @target_type_code = ModerationSubscriptionAdvisory.target_type_code(value)
  end

  def accept_action? = action == 'accept'
  def reject_action? = action == 'reject'
  def limit_action? = action == 'limit'
  def domain_target_type? = target_type == 'domain'

  attr_writer :moderation_subscription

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

    @new_record || id.nil? ? insert_record : update_record
    true
  end

  def save!(validate: true)
    raise Mastodon::Persistence::RecordInvalid, self unless save(validate: validate)

    true
  end

  def destroy
    if persisted?
      self.class.write { |db| ModerationSubscriptionAdvisoryQueries::Delete.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| ModerationSubscriptionAdvisoryQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSubscriptionAdvisory with 'id'=#{id.inspect}" unless row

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
      ModerationSubscriptionAdvisoryQueries::Insert.call(
        db, action: @action_code, target_key: target_key, target_type: @target_type_code,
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
    # Only action is mutable in normal flows; re-upsert the row.
    row = self.class.write do |db|
      ModerationSubscriptionAdvisoryQueries::Upsert.call(
        db, action: @action_code, target_key: target_key, target_type: @target_type_code,
            moderation_subscription_id: moderation_subscription_id,
            created_at: created_at || Time.current.floor(6), updated_at: updated_at
      )
    end
    row = self.class.read { |db| ModerationSubscriptionAdvisoryQueries::Find.call(db, id: id) }
    assign_row(row) if row
    self
  end
end
