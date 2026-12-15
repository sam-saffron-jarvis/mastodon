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

    def for_target_action(target_type:, target_key:, action:)
      row = read do |db|
        ModerationSuggestionQueries::FindByTarget.call(db, target_type: encode_target_type(target_type), target_key:, action: encode_action(action))
      end
      row && from_row(row)
    end

    def new_suggestion_ids
      read { |db| ModerationSuggestionQueries::NewIds.call(db, state: STATES.fetch('new')) }
    end

    def mark_mailed!(ids)
      set_states(ids, 'mailed', from_states: [STATES.fetch('new')])
    end

    def orphan_obsolete!(subscription_id, target_type:, action:, retained_keys:)
      ids = read do |db|
        ModerationSuggestionQueries::ObsoleteSubscriptionIds.call(
          db, moderation_subscription_id: subscription_id, target_type: encode_target_type(target_type),
              action: encode_action(action), retained_keys:
        )
      end
      return if ids.empty?

      write(UPDATE_SUBSCRIPTION_LABEL) { |db| ModerationSuggestionQueries::UpdateSubscriptionByIds.call(db, ids:, subscription_id:) }
    end

    def delete_orphans!
      ids = read { |db| ModerationSuggestionQueries::OrphanIds.call(db) }
      delete_owned(ids, nil)
    end

    def delete_for_subscription!(subscription_id)
      ids = read { |db| ModerationSuggestionQueries::SubscriptionIds.call(db, moderation_subscription_id: subscription_id) }
      delete_owned(ids, subscription_id)
    end

    def pluck(*columns)
      rows = read { |db| ModerationSuggestionQueries::Rows.call(db) }
      rows.map do |row|
        suggestion = from_row(row)
        values = columns.map { |column| suggestion.public_send(column) }
        values.size == 1 ? values.first : values
      end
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

    def refresh_from_advisories!(subscription_id, advisories)
      return if advisories.empty?

      now = Time.now.utc
      write(UPSERT_LABEL) do |db|
        advisories.each do |advisory|
          ModerationSuggestionQueries::Upsert.call(
            db, action: encode_action(advisory.action), state: STATES.fetch('new'),
                target_key: advisory.target_key, target_type: encode_target_type(advisory.target_type),
                moderation_subscription_id: subscription_id, created_at: now, updated_at: now
          )
        end
      end
    end

    def suggest_retraction!(target_type:, target_key:, moderation_subscription_id:)
      now = Time.now.utc
      row = write(UPSERT_LABEL) do |db|
        ModerationSuggestionQueries::Upsert.call(
          db, action: ACTIONS.fetch('retract'), state: STATES.fetch('new'), target_key:,
              target_type: encode_target_type(target_type), moderation_subscription_id:, created_at: now, updated_at: now
        )
      end
      from_row(row)
    end

    def target_ids(target_type:, target_key:)
      read { |db| ModerationSuggestionQueries::TargetIds.call(db, target_type:, target_key:) }
    end

    def set_states(ids, state, from_states: [], updated_at: nil)
      return 0 if ids.empty?

      write(UPDATE_STATE_LABEL) do |db|
        ModerationSuggestionQueries::UpdateStateByIds.call(db, ids:, state: encode_state(state), from_states:, updated_at:)
      end
    end

    def delete_owned(ids, subscription_id)
      return if ids.empty?

      write(DELETE_BY_IDS_LABEL) { |db| ModerationSuggestionQueries::DeleteByIds.call(db, ids:, subscription_id:) }
    end
    private :delete_owned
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

  def dismiss_target!
    ids = self.class.target_ids(target_type: target_type_value, target_key:)
    self.class.set_states(ids, 'dismissed')
  end

  def mark_as_applied!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.now.utc
    ApplicationRecord.transaction do
      changed = self.class.set_states([id], 'applied', updated_at: now)
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSuggestion with 'id'=#{id.inspect}" if changed.zero?

      siblings = self.class.target_ids(target_type: target_type_value, target_key:) - [id]
      self.class.set_states(siblings, 'dismissed')
    end
    self.state = :applied
    self.updated_at = now
    self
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
