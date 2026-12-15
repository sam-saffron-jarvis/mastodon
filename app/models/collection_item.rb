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


  class Relation
    include Enumerable

    def initialize(records = nil, collection: nil, loader: nil)
      @records = records
      @collection = collection
      @loader = loader
      @built = []
    end

    def to_a
      rows = @loader ? @loader.call : @records
      @built.reject!(&:persisted?) if @loader
      rows + @built
    end
    alias to_ary to_a
    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end
    def empty? = to_a.empty?
    def any?(*a, &b) = to_a.any?(*a, &b)
    def size = to_a.size
    alias length size
    def count(*a, &b) = a.empty? && !b ? to_a.size : to_a.count(*a, &b)
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def [](index) = to_a[index]
    def find(*ids)
      expects_array = ids.first.is_a?(Array)
      ids = ids.first if expects_array
      return [] if expects_array && ids.empty?

      found = ids.map do |id|
        cast = CollectionItem.cast_id(id)
        to_a.find { |record| record.id == cast } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find CollectionItem with 'id'=#{id.inspect}")
      end
      expects_array ? found : found.first
    end
    def find_by(attributes)
      attrs = normalize(attributes)
      to_a.find { |record| attrs.all? { |key, value| record.public_send(key) == value } }
    end
    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find CollectionItem with #{attributes.inspect}")
    end
    def where(attributes = nil)
      return self if attributes.nil?

      attrs = normalize(attributes)
      Relation.new(to_a.select { |record| attrs.all? { |key, value| value.is_a?(Array) ? value.map { |v| cast_value(key, v) }.include?(record.public_send(key)) : record.public_send(key) == cast_value(key, value) } }, collection: @collection)
    end
    def not(attributes = nil)
      return self if attributes.nil?

      attrs = normalize(attributes)
      Relation.new(to_a.reject { |record| attrs.all? { |key, value| value.is_a?(Array) ? value.map { |v| cast_value(key, v) }.include?(record.public_send(key)) : record.public_send(key) == cast_value(key, value) } }, collection: @collection)
    end
    def accepted = Relation.new(to_a.select(&:accepted?), collection: @collection)
    def accepted_partial(account) = Relation.new(to_a.select { |item| item.accepted? && (item.local? || item.account_id == account&.id) }, collection: @collection)
    def pending = Relation.new(to_a.select(&:pending?), collection: @collection)
    def includes(*) = self
    def preload(*) = self
    def references(*) = self
    def merge(*) = self
    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end
    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size) { |batch| yield batch }
    end
    def pluck(*columns)
      to_a.map { |record| columns.size == 1 ? record.public_send(columns.first) : columns.map { |c| record.public_send(c) } }
    end
    def delete_all
      to_a.each(&:destroy)
      0
    end
    def new(attributes = {})
      record = CollectionItem.new(attributes, collection: @collection)
      @built << record
      record
    end
    alias build new
    def create(attributes = {})
      new(attributes).tap(&:save)
    end
    def create!(attributes = {})
      new(attributes).tap(&:save!)
    end

    private

    def normalize(attributes)
      attrs = attributes.to_h.symbolize_keys
      attrs[:account_id] ||= attrs.delete(:account)&.id if attrs.key?(:account)
      attrs[:collection_id] ||= attrs.delete(:collection)&.id if attrs.key?(:collection)
      attrs
    end

    def cast_value(key, value)
      return value.to_s if key == :state && (value.is_a?(String) || value.is_a?(Symbol))
      return value.id if value.respond_to?(:id) && !value.is_a?(Integer)

      value
    end
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountCollectionItems.call(db) }
    end

    def local_request(account_id:, activity_uri:)
      return if account_id.blank? || activity_uri.blank?

      row = read { |db| StatusGraphQueries::LocalFeatureRequest.call(db, account_id:, activity_uri:) }
      instantiate(row.to_h) if row
    end

    def local_authorization(account_id:, approval_uri:)
      return if account_id.blank? || approval_uri.blank?

      row = read { |db| StatusGraphQueries::LocalFeatureAuthorization.call(db, account_id:, approval_uri:) }
      instantiate(row.to_h) if row
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindCollectionItem.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find CollectionItem with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys.sort == %i[account_id collection_id]
        row = read { |db| StatusGraphQueries::CollectionItemByAccount.call(db, collection_id: attrs[:collection_id], account_id: attrs[:account_id]) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      super
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:collection_id]
        return read { |db| StatusGraphQueries::CollectionItemsFor.call(db, collection_id: attrs[:collection_id]) }
          .map { |row| instantiate(row.to_h.stringify_keys) }
      end
      raise ArgumentError, "Unsupported CollectionItem condition: #{attributes.inspect}"
    end

    def ordered
      where({})
    end

    def pending_or_accepted
      where({}).select { |item| item.pending? || item.accepted? }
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
    persist_belongs_to_records!([@collection, @account])
    self.collection_id = @collection.id if @collection&.id
    self.account_id = @account.id if @account&.id
    if new_record? && (position.blank? || position == 1)
      self.position = self.class.read { |db| StatusGraphQueries::CollectionItemMaxPosition.call(db, collection_id: collection_id) }.to_i + 1
    end
    if new_record? && local_item_with_remote_account? && activity_uri.blank? && collection&.account
      self.activity_uri = [ActivityPub::TagManager.instance.uri_for(collection.account), '/feature_requests/', SecureRandom.uuid].join
    end
    return false if validate && !valid?

    binds = {
      activity_uri: activity_uri, approval_last_verified_at: approval_last_verified_at&.getutc&.floor(6),
      approval_uri: approval_uri, object_uri: object_uri, position: position || 1, state: state_value || 0,
      uri: uri, account_id: account_id, collection_id: collection&.id || collection_id,
      created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6),
    }
    was_new = new_record?
    row = self.class.write do |db|
      if was_new
        result = StatusGraphQueries::InsertCollectionItem.call(db, id:, **binds)
        StatusGraphQueries::IncrementCollectionItemCount.call(db, collection_id:, delta: 1)
        result
      else
        StatusGraphQueries::UpdateCollectionItem.call(db, id:, **binds.except(:created_at))
      end
    end
    raise Mastodon::Persistence::RecordNotFound unless row

    row.to_h.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    mark_persisted
    true
  rescue PG::Error => e
    translated = StatusGraph::Record::PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
    raise translated, "#{e.class}: #{e.message}" if translated

    raise
  end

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
        deleted = StatusGraphQueries::DeleteCollectionItem.call(db, id: id)
        StatusGraphQueries::IncrementCollectionItemCount.call(db, collection_id: collection_id, delta: -1) if deleted.positive?
      end
    end
    mark_destroyed
    self
  end

  private

  def unique_member
    return unless collection_id && account_id

    existing = self.class.find_by(collection_id:, account_id:)
    errors.add(:account_id, :taken) if existing && existing.id != id
  end
end
