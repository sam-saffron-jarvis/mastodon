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
  PROCESSING_BATCH_SIZE = 1_000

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
    def action_code(value) = value.nil? ? nil : (value.is_a?(Integer) ? value : ACTION_CODES[value.to_s])
    def target_type_code(value) = value.nil? ? nil : (value.is_a?(Integer) ? value : TARGET_TYPE_CODES[value.to_s])

    def from_row(row)
      instantiate(
        id: row.id, action: row.action, target_key: row.target_key,
        target_type: row.target_type, created_at: row.created_at,
        updated_at: row.updated_at,
        moderation_subscription_id: row.moderation_subscription_id
      )
    end

    def for_review_targets(targets)
      return [] if targets.empty?

      target_types, target_keys = targets.uniq.transpose
      rows = read { |db| ModerationSubscriptionAdvisoryQueries::ForReviewTargets.call(db, target_types: target_types.map { |type| target_type_code(type) }, target_keys:) }
      rows.map do |row|
        from_row(row).tap { |advisory| advisory.moderation_subscription = ModerationSubscription.instantiate(row.subscription) }
      end
    end

    def admin_page_for(subscription_id, page:)
      limit = Kaminari.config.default_per_page
      offset = ([page.to_i, 1].max - 1) * limit
      count, rows = read do |db|
        count = ModerationSubscriptionAdvisoryQueries::CountForSubscription.call(db, subscription_id:)
        rows = if offset < count
                 ModerationSubscriptionAdvisoryQueries::AdminPage.call(db, subscription_id:, limit:, offset:)
               else
                 []
               end
        [count, rows]
      end
      Kaminari.paginate_array(rows.map { |row| from_row(row) }, total_count: count, limit:, offset:)
    end

    def for_application(subscription_id, actions)
      action_ids = actions.map { |action| action_code(action) }
      advisories = []
      conflicting_ids = Set.new
      after_id = nil
      loop do
        query = ModerationSubscriptionAdvisoryQueries::ApplicationPage
        binds = { subscription_id:, actions: action_ids, limit: PROCESSING_BATCH_SIZE }
        if after_id
          query = query.variant(:after)
          binds[:after_id] = after_id
        end
        rows = read { |db| query.call(db, **binds) }
        rows.each do |row|
          advisories << from_row(row)
          conflicting_ids.add(row.id) if row.conflicting
        end
        break if rows.size < PROCESSING_BATCH_SIZE

        after_id = rows.last.id
      end
      [advisories, conflicting_ids]
    end

    def retained_domain_keys(subscription_id)
      rows = read { |db| ModerationSubscriptionAdvisoryQueries::DomainActions.call(db, subscription_id:, target_type: target_type_code('domain')) }
      allows, blocks = rows.partition { |row| row.action == action_code('accept') }
      [allows.map(&:target_key), blocks.map(&:target_key)]
    end

    def delete_for_subscription(subscription_id)
      write { |db| ModerationSubscriptionAdvisoryQueries::DeleteForSubscription.call(db, moderation_subscription_id: subscription_id) }
    end

    def remove_obsolete(subscription_id, target_type, retained_keys)
      write do |db|
        ModerationSubscriptionAdvisoryQueries::DeleteWhere.call(db, subscription_id:, target_type: target_type_code(target_type), retained_keys:)
      end
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| ModerationSubscriptionAdvisoryQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find ModerationSubscriptionAdvisory with 'id'=#{id.inspect}"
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

    def sync_entries(subscription_id, rows)
      now = Time.current.floor(6)
      Array(rows).each do |attrs|
        attrs = attrs.to_h.symbolize_keys
        ensure_target_key_normalized!(attrs)
        write do |db|
          ModerationSubscriptionAdvisoryQueries::Upsert.call(
            db,
            action: action_code(attrs[:action]), target_key: attrs[:target_key],
            target_type: target_type_code(attrs.fetch(:target_type, 'domain')),
            moderation_subscription_id: subscription_id,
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
