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
    @collection_items ||= FeaturedCollections::Members.new(self)
  end

  def collection_items=(items)
    @collection_items = FeaturedCollections::Members.new(self, drafts: Array(items))
    @items_for = nil
  end

  def account_ids
    pending_or_accepted_items.filter_map(&:account_id)
  end

  def accounts
    Account.where(id: account_ids)
  end

  def accepted_collection_items
    collection_items.select(&:accepted?)
  end

  def items_for(account = nil, include_accounts: false)
    @items_for ||= {}
    @items_for[[account&.id, include_accounts]] ||= begin
      owner_view = account&.id.present? && account.id == account_id
      items = collection_items.select { |item| item.accepted? || (owner_view && item.pending?) }
      if account
        blocked_ids = Block.blocked_ids(account.id)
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
      read { |db| FeaturedCollections::Queries::CountCollections.call(db) }
    end

    def first
      row = read { |db| FeaturedCollections::Queries::FirstCollection.call(db) }
      row && instantiate(row.to_h.stringify_keys)
    end

    def last
      row = read { |db| FeaturedCollections::Queries::LastCollection.call(db) }
      row && instantiate(row.to_h.stringify_keys)
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| FeaturedCollections::Queries::FindCollection.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Collection with 'id'=#{id.inspect}"
    end

    def by_uri(uri)
      return if uri.blank?

      row = read { |db| FeaturedCollections::Queries::ByUri.call(db, uri:) }
      instantiate(row.to_h) if row
    end

    def owned_by_uri(account_id:, uri:)
      return if uri.blank?

      row = read { |db| FeaturedCollections::Queries::OwnedByUri.call(db, account_id:, uri:) }
      instantiate(row.to_h) if row
    end

    def find_owned!(account_id:, id:)
      key = cast_id(id)
      row = read { |db| FeaturedCollections::Queries::OwnedById.call(db, account_id:, id: key) } if key
      raise Mastodon::Persistence::RecordNotFound unless row

      instantiate(row.to_h)
    end

    def owned_count(account_id)
      read { |db| FeaturedCollections::Queries::OwnedCount.call(db, account_id:) }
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
    built = @collection_items ? @collection_items.drafts : []
    row = self.class.write do |db|
      change_account = changes.key?('account_id')
      ids = built.map { |item| item.account_id || item.account&.id }
      ids << account_id if new_record? || change_account
      FeaturedCollections::Members.lock_account_keys!(db, ids)

      result = if new_record?
                 FeaturedCollections::Queries::InsertCollection.call(db, id:, **binds)
               else
                 FeaturedCollections::Queries::UpdateCollection.call(db, id:, change_account:, **binds.except(:created_at, :item_count))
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
      self.class.write do |db|
        FeaturedCollections::Queries::LockCollectionMembership.call(db, collection_id: id)
        Notification.where(activity_type: 'Collection', activity_id: id).destroy_all
        FeaturedCollections::Queries::DeleteCollection.call(db, id: id)
      end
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

    errors.add(:base, :too_many, count: limit) if self.class.owned_count(account.id) >= limit
  end
end
