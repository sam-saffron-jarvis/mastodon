# frozen_string_literal: true

# == Schema Information
#
# Table name: custom_emojis
#
#  id                           :bigint(8)        not null, primary key
#  disabled                     :boolean          default(FALSE), not null
#  domain                       :string
#  image_content_type           :string
#  image_file_name              :string
#  image_file_size              :integer
#  image_remote_url             :string
#  image_storage_schema_version :integer
#  image_updated_at             :datetime
#  shortcode                    :string           default(""), not null
#  uri                          :string
#  visible_in_picker            :boolean          default(TRUE), not null
#  created_at                   :datetime         not null
#  updated_at                   :datetime         not null
#  category_id                  :bigint(8)
#
class CustomEmoji
  include StatusGraph::Record
  include ActiveSupport::Callbacks
  include Paperclip::Callbacks
  include Paperclip::Validators
  include Attachmentable
  include Remotable

  LIMIT = 256.kilobytes
  MINIMUM_SHORTCODE_SIZE = 2
  MAX_SHORTCODE_SIZE = 128
  MAX_FEDERATED_SHORTCODE_SIZE = 2048

  SHORTCODE_RE_FRAGMENT = '[a-zA-Z0-9_]{2,}'

  SCAN_RE = /(?<=[^[:alnum:]:]|\n|^)
    :(#{SHORTCODE_RE_FRAGMENT}):
    (?=[^[:alnum:]:]|$)/x
  SHORTCODE_ONLY_RE = /\A#{SHORTCODE_RE_FRAGMENT}\z/

  IMAGE_MIME_TYPES = %w(image/png image/gif image/webp).freeze
  IMAGE_OPTIONS = {
    styles: { static: { format: 'png', convert_options: '-coalesce +profile "!icc,*" +set date:modify +set date:create +set date:timestamp', file_geometry_parser: FastGeometryParser } },
    processors: [:lazy_thumbnail],
  }.freeze

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new

  attribute :id, I
  attribute :disabled, B, default: false
  attribute :domain, ActiveModel::Type::String.new
  attribute :image_content_type, ActiveModel::Type::String.new
  attribute :image_file_name, ActiveModel::Type::String.new
  attribute :image_file_size, ActiveModel::Type::Integer.new
  attribute :image_remote_url, ActiveModel::Type::String.new
  attribute :image_storage_schema_version, ActiveModel::Type::Integer.new
  attribute :image_updated_at, T
  attribute :shortcode, ActiveModel::Type::String.new, default: ''
  attribute :uri, ActiveModel::Type::String.new
  attribute :visible_in_picker, B, default: true
  attribute :category_id, I
  attribute :created_at, T
  attribute :updated_at, T

  alias_method :domain_value, :domain
  alias_method :domain_value=, :domain=

  validates :shortcode, presence: true, format: { with: SHORTCODE_ONLY_RE }
  validates :shortcode, length: { minimum: MINIMUM_SHORTCODE_SIZE, maximum: MAX_FEDERATED_SHORTCODE_SIZE }
  validates :shortcode, length: { maximum: MAX_SHORTCODE_SIZE }, if: :local?
  validate :unique_shortcode, if: -> { shortcode.present? }

  define_paperclip_callbacks :post_process, :image_post_process, :image_validate
  validates :image, presence: true
  validates_attachment_content_type :image, content_type: IMAGE_MIME_TYPES
  validates_attachment_size :image, less_than: LIMIT
  validates_media_type_spoof_detection :image, if: -> { @image&.dirty? }
  before_image_validate { check_image_dimension(image) }
  validate { @image&.send(:flush_errors) }

  # Database hydration only assigns the URL. Federation callers decide when
  # to download it, using Remotable's SSRF-safe, byte-bounded request path.
  remotable_attachment :image, LIMIT, download_on_assign: false

  def domain
    domain_value
  end

  def domain=(value)
    self.domain_value = value.nil? ? nil : value.downcase.strip
  end

  def local?
    domain.nil?
  end

  def object_type
    :emoji
  end

  def self.attachment_definitions = { image: IMAGE_OPTIONS }

  def image
    @image ||= Paperclip::Attachment.new(:image, self, IMAGE_OPTIONS)
  end

  def image=(io)
    image.assign(io)
  end

  def image?
    image_file_name.present?
  end

  def category
    foreign_key = category_id
    return @category if category_loaded? && @loaded_category_id == foreign_key

    @category = foreign_key && CustomEmojiCategory.lookup(foreign_key)
    @loaded_category_id = foreign_key
    @category
  end

  def category=(record)
    self.category_id = record&.id
    preload_category(record)
  end

  def category_loaded?
    defined?(@category) ? true : false
  end

  def preload_category(record)
    @loaded_category_id = category_id
    @category = record
    self
  end

  def local_counterpart
    return @local_counterpart if defined?(@local_counterpart) && @counterpart_shortcode == shortcode

    preload_local_counterpart(local? ? self : self.class.by_shortcode(shortcode))
    @local_counterpart
  end

  def preload_local_counterpart(record)
    @counterpart_shortcode = shortcode
    @local_counterpart = record
  end

  def featured?
    category&.featured_emoji_id == id
  end

  def reload
    remove_instance_variable(:@category) if defined?(@category)
    remove_instance_variable(:@local_counterpart) if defined?(@local_counterpart)
    @image = nil
    super
  end

  def copy!
    copy = self.class.by_shortcode(shortcode) || self.class.new(shortcode:)
    copy.image = image
    copy.tap(&:save!)
  end

  def to_log_human_identifier
    shortcode
  end

  class << self
    def count
      read { |db| CustomEmojiQueries::Count.call(db) }
    end

    def each_for_export(category_id: nil, batch_size: 1000)
      return enum_for(:each_for_export, category_id:, batch_size:) unless block_given?

      query = category_id ? EmojiMaintenanceQueries::ExportCategory : EmojiMaintenanceQueries::ExportLocal
      binds = category_id ? { category_id: } : {}
      after_id = 0
      loop do
        rows = read { |db| query.call(db, **binds, after_id:, limit: batch_size) }
        rows.each { |row| yield instantiate(row.to_h) }
        break if rows.size < batch_size

        after_id = rows.last.id
      end
    end

    def preload_local_counterparts(records)
      remote_records = records.reject(&:local?)
      shortcodes = remote_records.map(&:shortcode).uniq
      local = read { |db| CustomEmojiQueries::LocalCounterparts.call(db, shortcodes: shortcodes) }
              .to_h { |row| [row.shortcode, instantiate(row.to_h)] }
      remote_records.each { |record| record.preload_local_counterpart(local[record.shortcode]) }
    end

    def parse_data(data)
      record = instantiate(data)
      record.preload_category(CustomEmojiCategory.lookup(record.category_id)) if record.category_id
      record
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| CustomEmojiQueries::Find.call(db, id: cast) } if cast)
      return parse_data(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find CustomEmoji with 'id'=#{id.inspect}"
    end

    def from_text(text, domain = nil, source: nil)
      return [] if text.blank?

      shortcodes = text.scan(SCAN_RE).map(&:first).uniq
      return [] if shortcodes.empty?

      EntityCache.instance.emoji(shortcodes, domain, source:)
    end

    def find_local!(id)
      cast = cast_id(id)
      row = read { |db| CustomEmojiQueries::FindLocal.call(db, id: cast) } if cast
      return parse_data(row.to_h) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find CustomEmoji with 'id'=#{id.inspect}"
    end

    def by_ids(ids)
      ids = Array(ids).filter_map { |id| cast_id(id) }.uniq
      rows = read { |db| CustomEmojiQueries::Selected.call(db, ids:) }
      CustomEmojiCategory.preload(rows.map { |row| instantiate(row.to_h) })
    end

    def by_shortcode(shortcode, domain: nil)
      row = read { |db| CustomEmojiQueries::ByShortcode.call(db, shortcode:, domain:) }
      parse_data(row.to_h) if row
    end

    def for_reaction(shortcode)
      row = read { |db| CustomEmojiQueries::Reaction.call(db, shortcode:) }
      parse_data(row.to_h) if row
    end

    def import_match(shortcode)
      row = read { |db| CustomEmojiQueries::ImportMatch.call(db, shortcode:) }
      parse_data(row.to_h) if row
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

    def normalize_value_for(name, value)
      if name.to_sym == :domain
        value.nil? ? nil : value.downcase.strip
      else
        attribute_types.fetch(name.to_s).cast(value)
      end
    end

    def listed
      records = read { |db| NativeCustomEmojiQueries::Listed.call(db, **NativeCustomEmojiQueries::LISTED_FILTERS) }
                .map { |row| instantiate(row.to_h) }
      CustomEmojiCategory.preload(records)
    end
  end

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    self.disabled = false if self[:disabled].nil?
    self.visible_in_picker = true if self[:visible_in_picker].nil?
    self.shortcode = '' if self[:shortcode].nil?
    return false if validate && !valid?

    pending_category = @category if @loaded_category_id == category_id && @category&.new_record?
    if validate && pending_category && !pending_category.valid?
      errors.add(:category, :invalid)
      return false
    end

    self.class.write do |db, transaction|
      if pending_category
        pending_category.save!
        self.category = pending_category
      end
      binds = {
        disabled: disabled? || false, domain: domain_value, image_content_type: image_content_type,
        image_file_name: image_file_name, image_file_size: image_file_size, image_remote_url: image_remote_url,
        image_storage_schema_version: image_storage_schema_version,
        image_updated_at: image_updated_at&.getutc&.floor(6), shortcode: shortcode, uri: uri,
        visible_in_picker: visible_in_picker?, category_id: category_id,
        created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6),
      }
      row = if new_record?
              CustomEmojiQueries::Insert.call(db, **binds)
            else
              CustomEmojiQueries::Update.call(db, id: id, **binds.except(:created_at))
            end
      next false unless row

      assign_attributes(row.to_h)
      image.save if @image&.dirty?
      mark_persisted
      transaction.after_commit { remove_entity_cache }
      true
    end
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
        CustomEmojiQueries::Delete.call(db, id: id)
        transaction.after_commit do
          image.destroy if image?
          remove_entity_cache
        end
      end
    end
    mark_destroyed
    self
  end

  alias destroy! destroy

  def disabled?
    !!self[:disabled]
  end

  def visible_in_picker?
    !!self[:visible_in_picker]
  end

  private

  def unique_shortcode
    taken = self.class.read { |db| CustomEmojiQueries::ShortcodeTaken.call(db, shortcode:, domain:, id:) }
    errors.add(:shortcode, :taken, value: shortcode) if taken
  end

  def remove_entity_cache
    Rails.cache.delete(EntityCache.instance.to_key(:emoji, shortcode, domain))
  end
end
