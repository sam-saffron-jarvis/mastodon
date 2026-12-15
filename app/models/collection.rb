# frozen_string_literal: true

# == Schema Information
#
# Table name: collections
#
#  id                       :bigint(8)        not null, primary key
#  description              :text
#  description_html         :text
#  discoverable             :boolean          not null
#  item_count               :integer          default(0), not null
#  language                 :string
#  local                    :boolean          not null
#  name                     :string           not null
#  original_number_of_items :integer
#  sensitive                :boolean          not null
#  uri                      :string
#  url                      :string
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  account_id               :bigint(8)        not null
#  tag_id                   :bigint(8)
#
class Collection
  include StatusGraph::Record

  MAX_ITEMS = 25
  NAME_LENGTH_LOCAL_LIMIT = 40
  NAME_LENGTH_HARD_LIMIT = 256
  DESCRIPTION_LENGTH_LOCAL_LIMIT = 100
  DESCRIPTION_LENGTH_HARD_LIMIT = 2048

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new

  attribute :id, I
  attribute :description, ActiveModel::Type::String.new
  attribute :description_html, ActiveModel::Type::String.new
  attribute :discoverable, B
  attribute :item_count, ActiveModel::Type::Integer.new, default: 0
  attribute :language, ActiveModel::Type::String.new
  attribute :local, B
  attribute :name, ActiveModel::Type::String.new
  attribute :original_number_of_items, ActiveModel::Type::Integer.new
  attribute :sensitive, B
  attribute :uri, ActiveModel::Type::String.new
  attribute :url, ActiveModel::Type::String.new
  attribute :account_id, I
  attribute :tag_id, I
  attribute :created_at, T
  attribute :updated_at, T

  validates :name, presence: true
  validates :name, length: { maximum: NAME_LENGTH_LOCAL_LIMIT }, if: :local?
  validates :name, length: { maximum: NAME_LENGTH_HARD_LIMIT }, if: :remote?
  validates :description, length: { maximum: DESCRIPTION_LENGTH_LOCAL_LIMIT }, if: :local?
  validates :description_html, length: { maximum: DESCRIPTION_LENGTH_HARD_LIMIT }, if: :remote?
  validates :local, inclusion: [true, false]
  validates :sensitive, inclusion: [true, false]
  validates :discoverable, inclusion: [true, false]
  validates :uri, presence: true, if: :remote?
  validates :original_number_of_items, presence: true, numericality: { greater_than_or_equal_to: 0 }, if: :remote?
  validates :language, language: { if: :local?, allow_nil: true }
  validate :tag_is_usable
  validate :items_do_not_exceed_limit, if: :local?
  validate :user_does_not_exceed_limit

  def remote?
    !local?
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  def preload_account(record)
    @account = record
    self
  end

  def tag
    return @tag if defined?(@tag)

    @tag = tag_id && Tag.find_by(id: tag_id)
  end

  def tag=(record)
    @tag = record
    self.tag_id = record&.id
  end

  def preload_tag(record)
    @tag = record
    self
  end

  def collection_items
    return @collection_items if defined?(@collection_items)

    @collection_items = CollectionItem::Relation.new(nil, collection: self, loader: -> {
      if id
        self.class.read { |db| StatusGraphQueries::CollectionItemsFor.call(db, collection_id: id) }
          .map { |row| CollectionItem.instantiate(row.to_h.stringify_keys.merge('collection' => self)) }
      else
        []
      end
    })
  end

  def collection_items=(items)
    @collection_items = CollectionItem::Relation.new(Array(items), collection: self)
    @items_for = nil
    items
  end

  def account_ids
    pending_or_accepted_items.filter_map(&:account_id)
  end

  def accounts
    Account.where(id: account_ids)
  end

  def accepted_collection_items
    CollectionItem::Relation.new(collection_items.select(&:accepted?), collection: self)
  end

  def preload_collection_items(items)
    @collection_items = items || []
    self
  end

  def items_for(account = nil, include_accounts: false)
    @items_for ||= {}
    @items_for[[account&.id, include_accounts]] ||= begin
      items = collection_items
      items = items.select { |i| i.accepted? || i.pending? } if account == self.account
      items = items.select(&:accepted?) unless account == self.account
      if account
        blocked_ids = Block.where(account_id: account.id).to_a.map(&:target_account_id)
        items = items.reject { |i| blocked_ids.include?(i.account_id) } if blocked_ids.any?
      end
      if include_accounts
        ids = items.map(&:account_id).compact.uniq
        accounts = Account.where(id: ids).index_by(&:id)
        items.each { |item| item.preload_account(accounts[item.account_id]) if item.account_id }
      end
      items
    end
  end

  def tag_name
    tag&.formatted_name
  end

  def tag_name=(new_name)
    self.tag = Tag.find_or_create_by_names(new_name).first
  end

  def object_type
    :featured_collection
  end

  def to_log_human_identifier
    account&.acct
  end

  def to_log_permalink
    ActivityPub::TagManager.instance.uri_for(self)
  end


  class Relation
    include Enumerable

    def initialize(records = nil, loader: nil)
      @records = records
      @loader = loader
    end

    def to_a
      @loader ? @loader.call : @records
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
        cast = Collection.cast_id(id)
        to_a.find { |record| record.id == cast } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Collection with 'id'=#{id.inspect}")
      end
      expects_array ? found : found.first
    end
    def find_by(attributes)
      attrs = normalize(attributes)
      to_a.find { |record| attrs.all? { |key, value| record.public_send(key) == value } }
    end
    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Collection with #{attributes.inspect}")
    end
    def where(attributes = nil)
      return self if attributes.nil?

      attrs = normalize(attributes)
      Relation.new(to_a.select { |record| attrs.all? { |key, value| value.is_a?(Array) ? value.include?(record.public_send(key)) : record.public_send(key) == value } })
    end
    def not(attributes = nil)
      return self if attributes.nil?

      attrs = normalize(attributes)
      Relation.new(to_a.reject { |record| attrs.all? { |key, value| value.is_a?(Array) ? value.include?(record.public_send(key)) : record.public_send(key) == value } })
    end
    def with_tag
      records = to_a
      tags = Tag.where(id: records.filter_map(&:tag_id).uniq).index_by(&:id)
      records.each { |record| record.preload_tag(tags[record.tag_id]) }
      Relation.new(records)
    end

    def ==(other) = other.respond_to?(:to_ary) && to_a == other.to_ary
    def discoverable = Relation.new(to_a.select(&:discoverable?))
    def order(*args)
      key = args.first.is_a?(Hash) ? args.first.keys.first : args.first
      dir = args.first.is_a?(Hash) ? args.first.values.first : :asc
      Relation.new(to_a.sort_by { |record| [record.public_send(key), record.id] }.then { |rows| dir.to_s == 'desc' ? rows.reverse : rows })
    end
    def offset(value) = Relation.new(to_a.drop(value.to_i))
    def limit(value) = Relation.new(to_a.first(value.to_i))
    def includes(*) = self
    def preload(*) = self
    def references(*) = self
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
    def find_or_initialize_by(attributes)
      find_by(attributes) || Collection.new(normalize(attributes))
    end

    private

    def normalize(attributes)
      attrs = attributes.to_h.symbolize_keys
      attrs[:account_id] ||= attrs.delete(:account)&.id if attrs.key?(:account)
      attrs[:id] ||= attrs.delete(:collection)&.id if attrs.key?(:collection)
      attrs
    end
  end

  def discoverable?
    !!self[:discoverable]
  end

  def local?
    !!self[:local]
  end

  def sensitive?
    !!self[:sensitive]
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountCollections.call(db) }
    end

    def first
      row = read { |db| StatusGraphQueries::FirstCollection.call(db) }
      row && instantiate(row.to_h.stringify_keys)
    end

    def last
      row = read { |db| StatusGraphQueries::LastCollection.call(db) }
      row && instantiate(row.to_h.stringify_keys)
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindCollection.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Collection with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:uri]
        row = read { |db| StatusGraphQueries::CollectionByUri.call(db, uri: attrs[:uri]) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      super
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:account_id]
        account_id = attrs[:account_id].respond_to?(:id) ? attrs[:account_id].id : attrs[:account_id]
        return Relation.new(nil, loader: -> {
          read { |db| StatusGraphQueries::CollectionsByAccount.call(db, account_id: account_id) }
            .map { |row| instantiate(row.to_h.stringify_keys) }
        })
      end
      if attrs.keys == [:id]
        ids = Array(attrs[:id]).filter_map { |id| cast_id(id) }.uniq
        rows = ids.empty? ? [] : read { |db| StatusGraphQueries::CollectionsByIds.call(db, ids: ids) }.map { |row| instantiate(row.to_h.stringify_keys) }
        return Relation.new(rows)
      end
      if attrs.keys == [:discoverable]
        return read { |db| attrs[:discoverable] ? StatusGraphQueries::DiscoverableCollections.call(db) : StatusGraphQueries::NonDiscoverableCollections.call(db) }
          .map { |row| instantiate(row.to_h.stringify_keys) }
      end
      if attrs.keys == [:local]
        return read { |db| attrs[:local] ? StatusGraphQueries::LocalCollections.call(db) : StatusGraphQueries::RemoteCollections.call(db) }
          .map { |row| instantiate(row.to_h.stringify_keys) }
      end
      raise ArgumentError, "Unsupported Collection condition: #{attributes.inspect}"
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
    %i[@account @tag @collection_items @items_for].each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
  end
  private :reset_association_caches_for_reload

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now unless new_record? && updated_at
    self.item_count ||= 0
    return false if validate && !valid?

    persist_belongs_to_records!([@account, @tag])
    self.account_id = @account.id if @account&.id
    self.tag_id = @tag.id if @tag&.id
    binds = {
      description: description, description_html: description_html, discoverable: discoverable? || false,
      item_count: item_count || 0, language: language, local: local? || false, name: name,
      original_number_of_items: original_number_of_items, sensitive: sensitive? || false,
      uri: uri, url: url, account_id: account_id, tag_id: tag&.id || tag_id,
      created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6),
    }
    built = defined?(@collection_items) ? @collection_items.select(&:new_record?) : []
    row = self.class.write do |db|
      result = if new_record?
                 StatusGraphQueries::InsertCollection.call(db, id:, **binds)
               else
                 StatusGraphQueries::UpdateCollection.call(db, id:, **binds.except(:created_at, :item_count))
               end
      raise Mastodon::Persistence::RecordNotFound unless result

      # Give the children a saved parent inside the transaction. The public
      # instance isn't marked persisted until every item has been written.
      if built.any?
        parent = self.class.instantiate(result.to_h).preload_account(account)
        built.each do |item|
          item.collection = parent
          item.save!
        end
      end
      result
    end
    row.to_h.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    self.item_count += built.size
    built.each { |item| item.collection = self }
    @items_for = nil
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
      Notification.where(activity_type: 'Collection', activity_id: id).destroy_all
      self.class.write { |db| StatusGraphQueries::DeleteCollection.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  private

  def pending_or_accepted_items
    collection_items.select { |i| i.accepted? || i.pending? }
  end

  def tag_is_usable
    return if tag.blank?

    errors.add(:tag_name, :unusable) unless tag.usable?
  end

  def items_do_not_exceed_limit
    errors.add(:collection_items, :too_many, count: MAX_ITEMS) if pending_or_accepted_items.size > MAX_ITEMS
  end

  def user_does_not_exceed_limit
    return unless new_record? && local?

    limit = account&.user&.role&.collection_limit
    return if limit.nil?

    errors.add(:base, :too_many, count: limit) if account.collections.count >= limit
  end
end
