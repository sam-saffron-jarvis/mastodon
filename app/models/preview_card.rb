# frozen_string_literal: true

# == Schema Information
#
# Table name: preview_cards
#
#  id                           :bigint(8)        not null, primary key
#  author_name                  :string           default(""), not null
#  author_url                   :string           default(""), not null
#  blurhash                     :string
#  description                  :string           default(""), not null
#  embed_url                    :string           default(""), not null
#  height                       :integer          default(0), not null
#  html                         :text             default(""), not null
#  image_content_type           :string
#  image_description            :string           default(""), not null
#  image_file_name              :string
#  image_file_size              :integer
#  image_storage_schema_version :integer
#  image_updated_at             :datetime
#  language                     :string
#  link_type                    :integer
#  max_score                    :float
#  max_score_at                 :datetime
#  provider_name                :string           default(""), not null
#  provider_url                 :string           default(""), not null
#  published_at                 :datetime
#  title                        :string           default(""), not null
#  trendable                    :boolean
#  type                         :integer          default("link"), not null
#  url                          :string           default(""), not null
#  width                        :integer          default(0), not null
#  created_at                   :datetime         not null
#  updated_at                   :datetime         not null
#  author_account_id            :bigint(8)
#  unverified_author_account_id :bigint(8)
#
class PreviewCard
  include StatusGraph::Record
  include ActiveSupport::Callbacks
  include Paperclip::Callbacks
  include Paperclip::Validators
  include Attachmentable
  include Remotable

  TYPES = %w(link photo video rich).freeze
  LINK_TYPES = %w(unknown article).freeze
  IMAGE_MIME_TYPES = ['image/jpeg', 'image/png', 'image/gif', 'image/webp'].freeze
  LIMIT = 8.megabytes
  BLURHASH_OPTIONS = { x_comp: 4, y_comp: 4 }.freeze
  URL_CHARACTER_LIMIT = 2692

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new
  F = ActiveModel::Type::Float.new

  attribute :id, I
  attribute :author_name, ActiveModel::Type::String.new, default: ''
  attribute :author_url, ActiveModel::Type::String.new, default: ''
  attribute :blurhash, ActiveModel::Type::String.new
  attribute :description, ActiveModel::Type::String.new, default: ''
  attribute :embed_url, ActiveModel::Type::String.new, default: ''
  attribute :height, ActiveModel::Type::Integer.new, default: 0
  attribute :html, ActiveModel::Type::String.new, default: ''
  attribute :image_content_type, ActiveModel::Type::String.new
  attribute :image_description, ActiveModel::Type::String.new, default: ''
  attribute :image_file_name, ActiveModel::Type::String.new
  attribute :image_file_size, ActiveModel::Type::Integer.new
  attribute :image_storage_schema_version, ActiveModel::Type::Integer.new
  attribute :image_updated_at, T
  attribute :language, ActiveModel::Type::String.new
  attribute :link_type, ActiveModel::Type::Integer.new, default: 0
  attribute :max_score, F
  attribute :max_score_at, T
  attribute :provider_name, ActiveModel::Type::String.new, default: ''
  attribute :provider_url, ActiveModel::Type::String.new, default: ''
  attribute :published_at, T
  attribute :title, ActiveModel::Type::String.new, default: ''
  attribute :trendable, B
  attribute :type, ActiveModel::Type::Integer.new, default: 0
  attribute :url, ActiveModel::Type::String.new, default: ''
  attribute :width, ActiveModel::Type::Integer.new, default: 0
  attribute :created_at, T
  attribute :updated_at, T
  attribute :author_account_id, I
  attribute :unverified_author_account_id, I

  alias_method :type_value, :type
  alias_method :type_value=, :type=
  alias_method :link_type_value, :link_type
  alias_method :link_type_value=, :link_type=

  attribute :image_remote_url, ActiveModel::Type::String.new

  attr_accessor :original_url

  validates :url, presence: true, url: true, length: { maximum: URL_CHARACTER_LIMIT }
  validate :validate_unique_url

  IMAGE_OPTIONS = {
    processors: [:lazy_thumbnail, :blurhash_transcoder],
    styles: ->(attachment) { attachment.instance.image_styles },
    convert_options: { all: '-quality 90 +profile "!icc,*" +set date:modify +set date:create +set date:timestamp' },
    validate_media_type: false,
  }.freeze

  def self.attachment_definitions = { image: IMAGE_OPTIONS }

  define_paperclip_callbacks :post_process, :image_post_process, :image_validate
  prepare_attachment_before_validation :image
  validates_attachment_content_type :image, content_type: IMAGE_MIME_TYPES
  validates_attachment_size :image, less_than: LIMIT
  validate { @image&.send(:flush_errors) }
  remotable_attachment :image, LIMIT

  def type
    TYPES[type_value || 0]
  end

  def type=(value)
    self.type_value = value.is_a?(String) || value.is_a?(Symbol) ? TYPES.index(value.to_s) : value
  end

  TYPES.each do |name|
    define_method(:"#{name}?") { type == name }
  end

  def link_type
    LINK_TYPES[link_type_value || 0]
  end

  def link_type=(value)
    self.link_type_value = value.is_a?(String) || value.is_a?(Symbol) ? LINK_TYPES.index(value.to_s) : value
  end

  LINK_TYPES.each do |name|
    define_method(:"#{name}?") { link_type == name }
  end

  def image
    @image ||= Paperclip::Attachment.new(:image, self, IMAGE_OPTIONS)
  end

  def image=(value)
    image.assign(value)
  end

  def image_styles
    original = { pixels: 230_400, file_geometry_parser: FastGeometryParser, convert_options: '-coalesce', blurhash: BLURHASH_OPTIONS }
    original[:format] = 'jpg' if image_content_type == 'image/gif'
    { original: original }
  end

  def author_account=(record)
    @author_account = record
    self.author_account_id = record&.id
  end

  def unverified_author_account=(record)
    @unverified_author_account = record
    self.unverified_author_account_id = record&.id
  end

  def image?
    image_file_name.present?
  end

  def author_account
    return @author_account if defined?(@author_account)

    @author_account = author_account_id && Account.find_by(id: author_account_id)
  end

  def preload_author_account(record)
    @author_account = record
    self
  end

  def unverified_author_account
    return @unverified_author_account if defined?(@unverified_author_account)

    @unverified_author_account = unverified_author_account_id && Account.find_by(id: unverified_author_account_id)
  end

  def preload_unverified_author_account(record)
    @unverified_author_account = record
    self
  end

  def trend
    return @trend if defined?(@trend)

    @trend = id && PreviewCardTrend.find_by(preview_card_id: id)
  end

  def preload_trend(record)
    @trend = record
    self
  end

  def trend=(record)
    record.preview_card = self if record
    @trend = record
  end

  def create_trend!(attributes = {})
    unless persisted?
      raise Mastodon::Persistence::RecordNotSaved, 'Cannot create a trend for an unsaved preview card'
    end

    @trend = PreviewCardTrend.create!(attributes.to_h.symbolize_keys.merge(preview_card: self))
  end

  def appropriate_for_trends?
    link? && article? && title.present? && description.present? && image.present? && provider_name.present?
  end

  def domain
    @domain ||= Addressable::URI.parse(url).normalized_host
  end

  attr_writer :provider

  def provider
    @provider ||= PreviewCardProvider.matching_domain(domain)
  end

  def trendable?
    if self[:trendable].nil?
      provider&.trendable?
    else
      self[:trendable]
    end
  end

  def requires_review?
    self[:trendable].nil? && (provider.nil? || provider.requires_review?)
  end

  def requires_review_notification?
    self[:trendable].nil? && (provider.nil? || provider.requires_review_notification?)
  end

  def decaying?
    max_score_at && max_score_at >= Trends.links.options[:max_score_cooldown].ago && max_score_at < 1.day.ago
  end

  attr_writer :provider

  def local?
    false
  end

  def missing_image?
    width.present? && height.present? && image_file_name.blank?
  end

  def save_with_optional_image!
    save!
  rescue Mastodon::Persistence::RecordInvalid
    self.image = nil
    save!
  end

  def record_trend_peak!(score:, at_time:)
    self.class.write do |db|
      RankedTrendQueries::UpdateLinkPeak.call(db, id: id, score: score, at_time: at_time.to_time.getutc.floor(6))
    end
    self.max_score = score
    self.max_score_at = at_time
  end

  def history
    @history ||= Trends::History.new('links', id)
  end

  def authors
    @authors ||= Array(serialized_authors)
  end

  class Author < ActiveModelSerializers::Model
    attributes :name, :url, :account

    def initialize(preview_card)
      super(
        name: preview_card.author_name,
        url: preview_card.author_url,
        account: preview_card.author_account
      )
    end
  end

  class CachedImages
    def initialize(before:, link_only:)
      @binds = { before: before.getutc.floor(6) }
      @parts = link_only ? [:link_only] : []
    end

    def count
      query = @parts.empty? ? PreviewCardQueries::CachedCount : PreviewCardQueries::CachedCount.variant(*@parts)
      PreviewCard.read { |db| query.call(db, **@binds) }
    end

    def reorder(order)
      raise ArgumentError, 'Preview card batches order by ID' unless order.nil?

      self
    end

    def find_in_batches(batch_size: 1000)
      return enum_for(:find_in_batches, batch_size: batch_size) unless block_given?

      after_id = nil
      loop do
        parts = after_id ? @parts + [:after] : @parts
        query = parts.empty? ? PreviewCardQueries::CachedBatch : PreviewCardQueries::CachedBatch.variant(*parts)
        binds = @binds.merge(limit: batch_size)
        binds[:after_id] = after_id if after_id
        rows = PreviewCard.read { |db| query.call(db, **binds) }
        break if rows.empty?

        after_id = rows.last.id
        yield rows.map { |row| PreviewCard.instantiate(row.to_h) }
        break if rows.size < batch_size
      end
    end
  end

  class ByIds
    include Enumerable

    def initialize(ids, descending: false)
      @ids = ids
      @descending = descending
    end

    def each(&block)
      return enum_for(:each) unless block

      to_a.each(&block)
    end

    def to_a
      @records ||= PreviewCard.find_many(@ids).sort_by { |record| @descending ? -record.id : record.id }
    end

    def order(id:)
      raise ArgumentError, "Unsupported preview card order: #{id}" unless %i(asc desc).include?(id)

      self.class.new(@ids, descending: id == :desc)
    end

    def update_all(attributes)
      unless attributes.to_h.symbolize_keys == { image_file_name: nil, image_content_type: nil, image_file_size: nil, image_updated_at: nil }
        raise ArgumentError, "Unsupported preview card batch update: #{attributes.keys.inspect}"
      end
      return 0 if @ids.empty?

      PreviewCard.write { |db| PreviewCardQueries::ClearImages.call(db, ids: @ids) }
    end
  end

  class Statuses
    include Enumerable

    def initialize(owner)
      @owner = owner
    end

    def each(&block)
      return enum_for(:each) unless block
      return self unless @owner.persisted?

      ids = PreviewCard.read { |db| PreviewCardQueries::StatusIds.call(db, preview_card_id: @owner.id) }
      Status.find_many(ids).each(&block)
    end

    def <<(status)
      @owner.save! if @owner.new_record?
      status.save! if status.new_record?
      PreviewCardsStatus.create!(status: status, preview_card: @owner)
      self
    end
  end

  def statuses = Statuses.new(self)

  class << self
    def cached_before(time, link_only: false)
      CachedImages.new(before: time, link_only: link_only)
    end

    def storage_bytes = read { |db| PreviewCardQueries::StorageBytes.call(db) }

    def where(id:)
      ByIds.new(Array(id).filter_map { |value| cast_id(value) }.uniq)
    end

    def find_many(ids)
      ids = Array(ids).filter_map { |id| cast_id(id) }
      read { |db| StatusGraphQueries::PreviewCardsByIds.call(db, ids: ids) }.map { |row| instantiate(row.to_h) }
    end

    def count
      read { |db| StatusGraphQueries::CountPreviewCards.call(db) }
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindPreviewCard.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find PreviewCard with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:url]
        row = read { |db| StatusGraphQueries::FindPreviewCardByUrl.call(db, url: attrs[:url]) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      super
    end

    def find_allowed_trend_by_url!(url)
      row = read { |db| StatusGraphQueries::FindPreviewCardByUrlWithAllowedTrend.call(db, url: url) }
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find PreviewCard with 'url'=#{url.inspect}"
    end

    def find_or_initialize_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      return find_by(url: attrs[:url]) || new(url: attrs[:url]) if attrs.keys == [:url]

      raise ArgumentError, "Unsupported PreviewCard condition: #{attributes.inspect}"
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
    %i[@author_account @unverified_author_account @trend @history @image @provider @domain @authors].each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
  end
  private :reset_association_caches_for_reload

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now if updated_at.nil? || (persisted? && @saved_snapshot['updated_at'] == self[:updated_at])
    self.author_name ||= ''
    self.author_url ||= ''
    self.description ||= ''
    self.embed_url ||= ''
    self.html ||= ''
    self.image_description ||= ''
    self.provider_name ||= ''
    self.provider_url ||= ''
    self.title ||= ''
    self.url ||= ''
    self.type_value = 0 if self[:type].nil?
    self.link_type_value = 0 if self[:link_type].nil?
    self.width = 0 if width.nil?
    self.height = 0 if height.nil?
    return false if validate && !valid?

    extract_dimensions if link?
    binds = {
      author_name: author_name, author_url: author_url, blurhash: blurhash, description: description,
      embed_url: embed_url, height: height, html: html, image_content_type: image_content_type,
      image_description: image_description, image_file_name: image_file_name, image_file_size: image_file_size,
      image_storage_schema_version: image_storage_schema_version,
      image_updated_at: image_updated_at&.getutc&.floor(6), language: language,
      link_type: link_type_value, max_score: max_score, max_score_at: max_score_at&.getutc&.floor(6),
      provider_name: provider_name, provider_url: provider_url,
      published_at: published_at&.getutc&.floor(6), title: title, trendable: self[:trendable],
      type: type_value, url: url, width: width, created_at: created_at&.getutc&.floor(6),
      updated_at: updated_at&.getutc&.floor(6), author_account_id: author_account_id,
      unverified_author_account_id: unverified_author_account_id,
    }
    self.class.write do |db|
      row = if new_record?
              StatusGraphQueries::InsertPreviewCard.call(db, **binds)
            else
              StatusGraphQueries::UpdatePreviewCard.call(db, id: id, **binds.except(:created_at))
            end
      next false unless row

      assign_attributes(row.to_h)
      @image&.save
      mark_persisted
      true
    end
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

  def destroy
    if persisted?
      self.class.write do |db, transaction|
        PreviewCardQueries::DeleteStatusLinks.call(db, id: id)
        StatusGraphQueries::DeletePreviewCard.call(db, id: id)
        transaction.after_commit { image.destroy } if image.present?
      end
    end
    mark_destroyed
    self
  end

  private

  def validate_unique_url
    return if url.blank? || errors.include?(:url)

    taken = self.class.read { |db| PreviewCardQueries::UrlTaken.call(db, url: url, id: id) }
    errors.add(:url, :taken) if taken
  end

  def extract_dimensions
    original = @image&.queued_for_write&.[](:original)
    return unless original

    width, height = FastImage.size(original.path)
    return unless width

    self.width = width
    self.height = height
  end

  def serialized_authors
    return unless author_name.present? || author_url.present? || author_account_id.present?

    PreviewCard::Author.new(self)
  end
end
