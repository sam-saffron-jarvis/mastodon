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

  UNIQUENESS_BASE = defined?(ActiveRecord::Base) && defined?(ActiveRecord::Validations::UniquenessValidator) ? ActiveRecord::Validations::UniquenessValidator : ActiveModel::EachValidator
  class UniquenessValidator < UNIQUENESS_BASE
    def validate_each(record, attribute, value)
      return if value.blank?

      conditions = { attribute.to_sym => value }
      Array(options[:scope]).each { |scope_attr| conditions[scope_attr.to_sym] = record.public_send(scope_attr) }
      existing = CustomEmoji::Collection.new(conditions).to_a.any? { |other| other.id != record.id }
      record.errors.add(attribute, :taken, value: value) if existing
    end
  end
  private_constant :UniquenessValidator, :UNIQUENESS_BASE

  validates :shortcode, presence: true, format: { with: SHORTCODE_ONLY_RE }
  validates :shortcode, length: { minimum: MINIMUM_SHORTCODE_SIZE, maximum: MAX_FEDERATED_SHORTCODE_SIZE }
  validates :shortcode, length: { maximum: MAX_SHORTCODE_SIZE }, if: :local?
  validates_with UniquenessValidator, attributes: [:shortcode], scope: :domain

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

    preload_local_counterpart(local? ? self : self.class.find_by(domain: nil, shortcode: shortcode))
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
    copy = self.class.find_or_initialize_by(domain: nil, shortcode: shortcode)
    copy.image = image
    copy.tap(&:save!)
  end

  def to_log_human_identifier
    shortcode
  end

  class Collection
    include Enumerable

    def initialize(conditions = {})
      @conditions = conditions.dup
    end

    attr_reader :conditions

    def to_a
      @to_a ||= self.class.load(@conditions)
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def ==(other) = other.respond_to?(:to_a) ? to_a == other.to_a : to_a == other
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def [](index) = to_a[index]
    def any?(*args, &block) = args.empty? && !block ? to_a.any? : to_a.any?(*args, &block)
    def include?(record) = to_a.include?(record)
    def find(&block) = block ? to_a.find(&block) : super
    def find_each(batch_size: 1000)
      return to_a.each unless block_given?

      to_a.each_slice(batch_size) { |batch| batch.each { |record| yield record } }
    end
    def find_in_batches(batch_size: 1000)
      return enum_for(:find_in_batches, batch_size:) unless block_given?

      to_a.each_slice(batch_size) { |batch| yield batch }
    end
    def pluck(*columns)
      flat = columns.flatten
      return to_a.map(&:id) if flat == [:id]

      to_a.map { |record| record.public_send(flat.first) }
    end
    def ids = to_a.map(&:id)
    def exists?(conditions = nil)
      conditions.nil? ? to_a.any? : !where(conditions).to_a.empty?
    end
    def to_a_paginated_by_id(limit, options = nil, **kwargs)
      options = (options || {}).to_h.symbolize_keys.merge(kwargs)
      rows = to_a
      max_id = options[:max_id]
      since_id = options[:since_id]
      rows = rows.select { |r| (max_id.blank? || r.id < max_id.to_i) && (since_id.blank? || r.id > since_id.to_i) }
      rows.sort_by { |r| -r.id }.first(limit.to_i)
    end

    def local = with(local: true, remote: nil, domain: nil)
    def remote = with(remote: true, local: nil)
    def enabled = with(enabled: true, disabled: nil)
    def disabled = with(disabled: true, enabled: nil)
    def alphabetic = with(order: :alphabetic)

    def order(column)
      raise ArgumentError, "Unsupported CustomEmoji order: #{column}" unless column == :id

      with(order: :id)
    end

    def by_domain_and_subdomains(domain)
      with(domain_subdomains: true, domain: domain)
    end

    def where(condition = nil, *args)
      if condition.nil?
        self
      elsif condition.is_a?(Hash)
        with(condition)
      elsif condition.is_a?(String) && condition.strip.casecmp?('LOWER(shortcode) = ?') && args.size == 1
        with(shortcode_lower: args.first)
      elsif condition.is_a?(String) && condition.strip.casecmp?('shortcode = ?') && args.size == 1
        with(shortcode: args.first)
      else
        raise ArgumentError, "Unsupported CustomEmoji condition: #{condition.inspect}"
      end
    end

    def find(id)
      cast = CustomEmoji.cast_id(id)
      record = cast && where(id: cast).to_a.find { |emoji| emoji.id == cast }
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find CustomEmoji with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, *args)
      scope = if attributes.is_a?(Hash)
                where(attributes)
              elsif attributes.is_a?(String)
                where(attributes, *args)
              else
                raise ArgumentError, "Unsupported CustomEmoji condition: #{attributes.inspect}"
              end
      scope.to_a.first
    end

    def find_by!(attributes = nil, *args)
      find_by(attributes, *args) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find CustomEmoji with #{attributes.inspect}")
    end

    def search(shortcode)
      with(pattern: "%#{shortcode}%")
    end

    def sum(column)
      to_a.sum { |record| record.public_send(column).to_i }
    end

    def merge(other)
      other_conditions = other.respond_to?(:conditions) ? other.conditions : raise(ArgumentError, 'unsupported merge')
      with(other_conditions)
    end

    def merge!(other)
      other_conditions = other.respond_to?(:conditions) ? other.conditions : raise(ArgumentError, 'unsupported merge')
      @conditions = @conditions.merge(other_conditions)
      @to_a = nil
      self
    end

    def delete_all
      to_a.each(&:destroy)
      0
    end

    def update_all(attributes)
      attrs = attributes.to_h.symbolize_keys
      rows = to_a
      rows.each do |record|
        record.assign_attributes(attrs)
        record.save(validate: false)
      end
      rows.size
    end

    def ordered_by_category
      with(order: :category)
    end

    def page(number)
      per = CustomEmoji.default_per_page
      offset = ([number.to_i, 1].max - 1) * per
      total = self.class.rows(@conditions, count_only: true)
      records = if @conditions[:order] == :id
                  to_a.slice(offset, per) || []
                elsif offset < total
                  self.class.load(@conditions, limit: per, offset: offset)
                else
                  []
                end
      Kaminari.paginate_array(records, total_count: total, limit: per, offset: offset)
    end

    def self.load(conditions, **pagination)
      records = rows(conditions, **pagination).map { |row| CustomEmoji.instantiate(row.to_h) }
      records.sort_by!(&:id) if conditions[:order] == :id
      CustomEmojiCategory.preload(records)
      records
    end

    def self.rows(conditions, count_only: false, limit: nil, offset: nil)
      attrs = conditions.dup
      parts = []
      binds = {}
      local = attrs.delete(:local)
      remote = attrs.delete(:remote)
      if local
        parts << :local
        attrs.delete(:domain)
        attrs.delete(:domain_subdomains)
      elsif remote
        parts << :remote
      end
      parts << :enabled if attrs.delete(:enabled)
      parts << :disabled if attrs.delete(:disabled)
      if attrs.delete(:domain_subdomains)
        parts << :domain_subdomains
        binds[:domain] = attrs.delete(:domain)
      elsif attrs.key?(:domain)
        value = attrs.delete(:domain)
        if value.nil?
          parts << :local unless remote
        elsif value.is_a?(Array)
          parts << :domains
          binds[:domains] = value
        else
          parts << :domain
          binds[:domain] = value
        end
      end
      if attrs.key?(:category_id)
        parts << :category_id
        binds[:category_id] = attrs.delete(:category_id)
      end
      if attrs.key?(:id)
        parts << :ids
        binds[:ids] = Array(attrs.delete(:id))
      end
      if attrs.key?(:ids)
        parts << :ids
        binds[:ids] = attrs.delete(:ids)
      end
      if attrs.key?(:shortcode)
        parts << :shortcode
        binds[:shortcode] = attrs.delete(:shortcode)
      end
      if attrs.key?(:shortcode_lower)
        parts << :shortcode_lower
        binds[:shortcode_lower] = attrs.delete(:shortcode_lower)
      end
      if attrs.key?(:pattern)
        parts << :pattern
        binds[:pattern] = attrs.delete(:pattern)
      end
      parts << :none if attrs.delete(:none)
      order = attrs.delete(:order)
      raise ArgumentError, "Unsupported CustomEmoji condition: #{attrs.inspect}" unless attrs.empty?

      if count_only
        query = StatusGraphQueries::CountFilteredCustomEmojis
      else
        query = StatusGraphQueries::CustomEmojis
        parts << (order == :category ? :category_order : :alphabetic)
        if limit
          parts << :page
          binds.merge!(limit: limit, offset: offset)
        end
      end
      query = query.variant(*parts) unless parts.empty?
      CustomEmoji.read { |db| query.call(db, **binds) }
    end

    def with(conditions)
      Collection.new(@conditions.merge(conditions.to_h.symbolize_keys))
    end
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountCustomEmojis.call(db) }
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
      local = read { |db| StatusGraphQueries::LocalEmojiCounterparts.call(db, shortcodes: shortcodes) }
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
      row = (read { |db| StatusGraphQueries::FindCustomEmoji.call(db, id: cast) } if cast)
      return parse_data(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find CustomEmoji with 'id'=#{id.inspect}"
    end

    def from_text(text, domain = nil, source: nil)
      return [] if text.blank?

      shortcodes = text.scan(SCAN_RE).map(&:first).uniq
      return [] if shortcodes.empty?

      EntityCache.instance.emoji(shortcodes, domain, source:)
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys.sort == %i[domain shortcode]
        query = attrs[:domain].nil? ? StatusGraphQueries::EmojiByLocalShortcode : StatusGraphQueries::EmojiByRemoteShortcode
        row = attrs[:domain].nil? ? read { |db| query.call(db, shortcode: attrs[:shortcode]) } : read { |db| query.call(db, shortcode: attrs[:shortcode], domain: attrs[:domain]) }
        return row && parse_data(row.to_h.stringify_keys)
      end
      if attrs.keys == [:shortcode]
        row = read { |db| StatusGraphQueries::EmojiByShortcode.call(db, shortcode: attrs[:shortcode]) }
        return row && parse_data(row.to_h.stringify_keys)
      end
      super
    end

    def where(attributes = {})
      Collection.new(attributes.to_h.symbolize_keys)
    end

    def local = Collection.new(local: true)
    def remote = Collection.new(remote: true)
    def enabled = Collection.new(enabled: true)
    def alphabetic = Collection.new
    def none = Collection.new(none: true)

    def by_domain_and_subdomains(domain)
      Collection.new(domain_subdomains: true, domain: domain)
    end

    def sum(column)
      to_a.sum { |record| record.public_send(column).to_i }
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

    def all
      Collection.new
    end

    def first(*args) = all.first(*args)
    def last(*args) = all.last(*args)

    def find_or_initialize_by(attributes = nil, **kwargs)
      attrs = (attributes || {}).to_h.merge(kwargs)
      existing = find_by(attrs.slice(:domain, :shortcode)) || find_by(attrs.slice(:id).compact)
      existing || new(attrs)
    end

    def listed
      records = read { |db| NativeCustomEmojiQueries::Listed.call(db, **NativeCustomEmojiQueries::LISTED_FILTERS) }
                .map { |row| instantiate(row.to_h) }
      CustomEmojiCategory.preload(records)
    end

    def search(shortcode)
      Collection.new(pattern: "%#{shortcode}%")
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
              StatusGraphQueries::InsertCustomEmoji.call(db, **binds)
            else
              StatusGraphQueries::UpdateCustomEmoji.call(db, id: id, **binds.except(:created_at))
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
        StatusGraphQueries::DeleteCustomEmoji.call(db, id: id)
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

  def remove_entity_cache
    Rails.cache.delete(EntityCache.instance.to_key(:emoji, shortcode, domain))
  end

end
