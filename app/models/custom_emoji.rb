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

class CustomEmoji < ApplicationRecord
  include Attachmentable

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

  has_one :local_counterpart, -> { where(domain: nil) }, class_name: 'CustomEmoji', primary_key: :shortcode, foreign_key: :shortcode, inverse_of: false, dependent: nil

  has_attached_file :image, styles: { static: { format: 'png', convert_options: '-coalesce +profile "!icc,*" +set date:modify +set date:create +set date:timestamp', file_geometry_parser: FastGeometryParser } }, validate_media_type: false, processors: [:lazy_thumbnail]

  normalizes :domain, with: ->(domain) { domain.downcase.strip }

  validates_attachment :image, content_type: { content_type: IMAGE_MIME_TYPES }, presence: true, size: { less_than: LIMIT }
  validates :shortcode, uniqueness: { scope: :domain }, format: { with: SHORTCODE_ONLY_RE }, length: { minimum: MINIMUM_SHORTCODE_SIZE, maximum: MAX_FEDERATED_SHORTCODE_SIZE }
  validates :shortcode, length: { maximum: MAX_SHORTCODE_SIZE }, if: :local?

  scope :local, -> { where(domain: nil) }
  scope :remote, -> { where.not(domain: nil) }
  scope :enabled, -> { where(disabled: false) }
  scope :alphabetic, -> { order(domain: :asc, shortcode: :asc) }
  scope :by_domain_and_subdomains, ->(domain) { where(domain: domain).or(where(arel_table[:domain].matches("%.#{domain}"))) }
  scope :listed, -> { local.enabled.where(visible_in_picker: true) }

  remotable_attachment :image, LIMIT

  before_save :save_pending_category, if: :pending_category?
  after_commit :remove_entity_cache

  def local?
    domain.nil?
  end

  def object_type
    :emoji
  end

  # As with belongs_to, a cached target (including nil) belongs to one FK.
  def category
    foreign_key = category_id
    return @category if category_loaded? && @loaded_category_id == foreign_key

    @category = foreign_key && CustomEmojiCategory.find_by(id: foreign_key)
    @loaded_category_id = foreign_key
    @category
  end

  def category=(record)
    self.category_id = record&.id
    preload_category(record)
  end

  # Like the stock association's loaded? flag, this stays true for a stale
  # target; the reader decides whether it needs to fetch the current FK.
  def category_loaded?
    defined?(@category) ? true : false
  end

  def preload_category(record)
    @loaded_category_id = category_id
    @category = record
    self
  end

  def featured?
    category&.featured_emoji_id == id
  end

  def reload(*)
    remove_instance_variable(:@category) if defined?(@category)
    super
  end

  def copy!
    copy = self.class.find_or_initialize_by(domain: nil, shortcode: shortcode)
    copy.image = image
    copy.tap(&:save!)
  end

  def to_log_human_identifier
    shortcode
  end

  class << self
    def from_text(text, domain = nil, source: Qsql.source)
      return [] if text.blank?

      shortcodes = text.scan(SCAN_RE).map(&:first).uniq

      return [] if shortcodes.empty?

      EntityCache.instance.emoji(shortcodes, domain, source:)
    end

    def search(shortcode)
      where(arel_table[:shortcode].matches("%#{sanitize_sql_like(shortcode)}%"))
    end
  end

  private

  # The retired belongs_to autosaved a new category with the emoji in the same
  # transaction. A new invalid category made the foreign key nil, matching the
  # stock association's silent skip.
  def save_pending_category
    if @category.valid?
      @category.save
      self.category_id = @category.id
      preload_category(@category)
    else
      self.category_id = nil
    end
  end

  def pending_category?
    category_loaded? && @category.is_a?(CustomEmojiCategory) && !@category.persisted? && @loaded_category_id == category_id
  end

  def remove_entity_cache
    Rails.cache.delete(EntityCache.instance.to_key(:emoji, shortcode, domain))
  end
end
