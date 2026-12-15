# frozen_string_literal: true

# == Schema Information
#
# Table name: collection_items
#
#  id                        :bigint(8)        not null, primary key
#  activity_uri              :string
#  approval_last_verified_at :datetime
#  approval_uri              :string
#  object_uri                :string
#  position                  :integer          default(1), not null
#  state                     :integer          default("pending"), not null
#  uri                       :string
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  account_id                :bigint(8)
#  collection_id             :bigint(8)        not null
#
class CollectionItem
  include StatusGraph::Record

  STATES = %w(pending accepted rejected revoked).freeze

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :activity_uri, ActiveModel::Type::String.new
  attribute :approval_last_verified_at, T
  attribute :approval_uri, ActiveModel::Type::String.new
  attribute :object_uri, ActiveModel::Type::String.new
  attribute :position, ActiveModel::Type::Integer.new, default: 1
  attribute :state, ActiveModel::Type::Integer.new, default: 0
  attribute :uri, ActiveModel::Type::String.new
  attribute :account_id, I
  attribute :collection_id, I
  attribute :created_at, T
  attribute :updated_at, T

  alias_method :state_value, :state
  alias_method :state_value=, :state=

  validates :position, numericality: { only_integer: true, greater_than: 0 }
  validates :state, inclusion: { in: STATES }
  validates :collection, presence: true
  validates :account, presence: true, if: :accepted?
  validates :object_uri, presence: true, unless: :account
  validates :uri, presence: true, if: :remote_item_with_remote_account?
  validates :approval_uri, presence: true, if: -> { remote? && accepted? && !with_local_account? }
  validates :activity_uri, presence: true, if: :local_item_with_remote_account?
  validate :unique_member

  def initialize(attributes = nil, collection: nil, account: nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    attrs['collection_id'] ||= collection.id if collection&.id
    attrs['account_id'] ||= account.id if account&.id
    @collection = collection if collection
    @account = account if account
    super(attrs)
  end

  def position=(value)
    @position_assigned = !value.nil?
    super
  end

  def position_before_type_cast
    @attributes['position'].value_before_type_cast
  end

  def state
    STATES[state_value] if state_value && state_value.between?(0, STATES.size - 1)
  end

  def state=(value)
    self.state_value = value.is_a?(String) || value.is_a?(Symbol) ? STATES.index(value.to_s) : value
  end

  STATES.each do |name|
    define_method(:"#{name}?") { state == name }
    define_method(:"#{name}!") { update!(state: name) }
  end

  alias reject! rejected!
  alias revoke! revoked!

  def collection
    return @collection if defined?(@collection)

    @collection = collection_id && Collection.find_by(id: collection_id)
  end

  def preload_collection(record)
    @collection = record
    self
  end

  def collection=(record)
    @collection = record
    self.collection_id = record&.id
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def preload_account(record)
    @account = record
    self
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  def local?
    collection.nil? ? true : collection.local?
  end

  def remote?
    !local?
  end

  def with_local_account? = !!account&.local?
  def local_item_with_remote_account? = local? && !!account&.remote?
  def remote_item_with_remote_account? = remote? && !!account&.remote?

  def object_type = :featured_item
  def sign? = true


  class << self
    def count
      read { |db| FeaturedCollections::Queries::CountCollectionItems.call(db) }
    end

    def local_request(account_id:, activity_uri:)
      return if account_id.blank? || activity_uri.blank?

      row = read { |db| FeaturedCollections::Queries::LocalFeatureRequest.call(db, account_id:, activity_uri:) }
      instantiate(row.to_h) if row
    end

    def local_authorization(account_id:, approval_uri:)
      return if account_id.blank? || approval_uri.blank?

      row = read { |db| FeaturedCollections::Queries::LocalFeatureAuthorization.call(db, account_id:, approval_uri:) }
      instantiate(row.to_h) if row
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| FeaturedCollections::Queries::FindCollectionItem.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find CollectionItem with 'id'=#{id.inspect}"
    end

    def find_curated!(account_id:, id:)
      key = cast_id(id)
      row = read { |db| FeaturedCollections::Queries::CuratedMember.call(db, account_id:, id: key) } if key
      raise Mastodon::Persistence::RecordNotFound unless row

      instantiate(row.to_h)
    end

    def find_accepted!(account_id:, id:)
      key = cast_id(id)
      row = read { |db| FeaturedCollections::Queries::AcceptedMember.call(db, account_id:, id: key, accepted: STATES.index('accepted')) } if key
      raise Mastodon::Persistence::RecordNotFound unless row

      instantiate(row.to_h)
    end

    def create(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save!
      record
    end
  end

  def reset_association_caches_for_reload
    %i[@collection @account].each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
  end
  private :reset_association_caches_for_reload

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now unless new_record? && updated_at
    if new_record? && !@position_assigned
      next_position = self.class.read { |db| FeaturedCollections::Queries::CollectionItemMaxPosition.call(db, collection_id:) }.to_i + 1
      _write_attribute('position', next_position)
    end
    if new_record? && local_item_with_remote_account? && activity_uri.blank? && collection&.account
      self.activity_uri = [ActivityPub::TagManager.instance.uri_for(collection.account), '/feature_requests/', SecureRandom.uuid].join
    end
    return false if validate && !valid?

    was_new = new_record?
    row = self.class.write do |db|
      persist_belongs_to_records!([@collection, @account])
      self.collection_id = @collection.id if @collection&.id
      self.account_id = @account.id if @account&.id
      persist_item(db, was_new:)
    end
    raise Mastodon::Persistence::RecordNotFound unless row

    row.to_h.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    mark_persisted
    true
  end

  def persist_item(db, was_new:)
    binds = {
      activity_uri: activity_uri, approval_last_verified_at: approval_last_verified_at&.getutc&.floor(6),
      approval_uri: approval_uri, object_uri: object_uri, position: position || 1, state: state_value || 0,
      uri: uri, account_id: account_id, collection_id: collection&.id || collection_id,
      created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6),
    }
    if was_new
      result = FeaturedCollections::Queries::InsertCollectionItem.call(db, id:, **binds)
      FeaturedCollections::Queries::IncrementCollectionItemCount.call(db, collection_id:, delta: 1)
      result
    else
      FeaturedCollections::Queries::UpdateCollectionItem.call(db, id:, **binds.except(:created_at))
    end
  end
  private :persist_item

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def update(attributes)
    assign_attributes(attributes)
    save
  end

  def update!(attributes)
    assign_attributes(attributes)
    save!
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, "Could not destroy #{self.class.name}")
  end

  def destroy
    if persisted?
      self.class.write do |db|
        deleted = FeaturedCollections::Queries::DeleteCollectionItem.call(db, id: id)
        FeaturedCollections::Queries::IncrementCollectionItemCount.call(db, collection_id: collection_id, delta: -1) if deleted.positive?
      end
    end
    mark_destroyed
    self
  end

  private

  def unique_member
    return unless collection_id && account_id

    existing = self.class.read { |db| FeaturedCollections::Queries::CollectionItemByAccount.call(db, collection_id:, account_id:) }
    errors.add(:account_id, :taken) if existing && existing.id != id
  end
end
