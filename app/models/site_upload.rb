# frozen_string_literal: true

# == Schema Information
#
# Table name: site_uploads
#
#  id                :bigint(8)        not null, primary key
#  blurhash          :string
#  file_content_type :string
#  file_file_name    :string
#  file_file_size    :integer
#  file_updated_at   :datetime
#  meta              :json
#  var               :string           default(""), not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#
# Plain ActiveModel replacement for the retired SiteUpload AR model. File
# storage keeps the existing Paperclip attachment semantics.
class SiteUpload
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveSupport::Callbacks
  include Paperclip::Callbacks
  include Paperclip::Validators
  include Attachmentable

  FAVICON_SIZES = [16, 32, 48].freeze
  APPLE_ICON_SIZES   = [57, 60, 72, 76, 114, 120, 144, 152, 167, 180, 1024].freeze
  ANDROID_ICON_SIZES = [36, 48, 72, 96, 144, 192, 256, 384, 512].freeze

  APP_ICON_SIZES = (APPLE_ICON_SIZES + ANDROID_ICON_SIZES).uniq.freeze

  STYLES = {
    app_icon:
      APP_ICON_SIZES.to_h do |size|
        [:"#{size}", { format: 'png', geometry: "#{size}x#{size}#", file_geometry_parser: FastGeometryParser }]
      end.freeze,

    favicon:
      FAVICON_SIZES.to_h do |size|
        [:"#{size}", { format: 'png', geometry: "#{size}x#{size}#", file_geometry_parser: FastGeometryParser }]
      end.freeze,

    thumbnail: {
      '@1x': {
        format: 'png',
        geometry: '1200x630#',
        file_geometry_parser: FastGeometryParser,
        blurhash: {
          x_comp: 4,
          y_comp: 4,
        }.freeze,
      },

      '@2x': {
        format: 'png',
        geometry: '2400x1260#',
        file_geometry_parser: FastGeometryParser,
      }.freeze,
    }.freeze,

    mascot: {}.freeze,
  }.freeze

  INSERT_LABEL = 'SiteUploadQueries::Insert'.freeze
  UPDATE_LABEL = 'SiteUploadQueries::Update'.freeze
  DELETE_LABEL = 'SiteUploadQueries::Delete'.freeze

  attribute :id, :integer, limit: 8
  attribute :blurhash, :string
  attribute :file_content_type, :string
  attribute :file_file_name, :string
  attribute :file_file_size, :integer
  attribute :file_updated_at, ActiveModel::Type::DateTime.new
  attribute :meta
  attribute :var, :string, default: ''
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :var, presence: true
  validate :validate_var_uniqueness
  define_paperclip_callbacks :post_process, :file_post_process, :file_validate
  prepare_attachment_before_validation :file
  validates_attachment_content_type :file, content_type: %r{\Aimage/.*\z}
  validates_media_type_spoof_detection :file, if: -> { file.dirty? }
  validates :file, presence: true
  validate { file.send(:flush_errors) }

  class Collection
    include Enumerable

    def initialize(conditions = {})
      @conditions = conditions
    end

    def where(conditions = {})
      Collection.new(@conditions.merge(conditions.to_h.symbolize_keys))
    end

    def first_or_initialize(attributes = {})
      attrs = @conditions.merge(attributes.to_h.symbolize_keys)
      var = attrs[:var]&.to_s
      var ? (SiteUpload.find_by(var:) || SiteUpload.new(attrs)) : SiteUpload.new(attrs)
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:var]
        return SiteUpload.find_by(var: attrs[:var].to_s)
      end

      SiteUpload.where(attrs).first
    end

    def to_a
      rows = if @conditions.key?(:var)
               SiteUpload.read { |db| SiteUploadQueries::ByVar.call(db, var: @conditions[:var].to_s) }
             elsif @conditions.key?(:id)
               SiteUpload.read { |db| SiteUploadQueries::ByIds.call(db, ids: Array(@conditions[:id]).map(&:to_i)) }
             else
               []
             end
      rows.map { |row| SiteUpload.from_row(row) }
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def size = to_a.size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*args) = to_a.first(*args)
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      record = new(attributes)
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      attrs = row.to_h
      attrs[:meta] = row.meta if row.respond_to?(:meta)
      instantiate(attrs)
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

    def all
      Collection.new
    end

    def where(conditions = {})
      Collection.new.where(conditions)
    end

    def find(id)
      row = read { |db| SiteUploadQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find SiteUpload with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:var]
        row = read { |db| SiteUploadQueries::FindByVar.call(db, var: attrs[:var].to_s) }
        return row ? from_row(row) : nil
      end

      where(attrs).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find SiteUpload")
    end

    def count
      read { |db| SiteUploadQueries::Count.call(db) }
    end

    def sum(column = nil)
      raise ArgumentError, "unsupported SiteUpload.sum column #{column.inspect}" unless column.to_s == 'file_file_size'

      read { |db| SiteUploadQueries::SumFileFileSize.call(db) }
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
    @destroyed = false
    @file_attachment = nil
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def meta
    raw = self[:meta]
    return nil if raw.nil?
    return raw if raw.is_a?(Hash)

    raw.to_s.empty? ? nil : ActiveSupport::JSON.decode(raw)
  end

  def meta=(value)
    self[:meta] = value.nil? || value.is_a?(String) ? value : ActiveSupport::JSON.encode(value)
  end

  def file
    @file_attachment ||= Paperclip::Attachment.new(
      :file, self,
      styles: ->(attachment) { STYLES.fetch(attachment.instance.var.to_sym, {}) },
      convert_options: { all: '-coalesce +profile "!icc,*" +set date:modify +set date:create +set date:timestamp' },
      processors: [:lazy_thumbnail, :blurhash_transcoder, :type_corrector]
    )
  end

  def file=(io)
    file.assign(io)
  end

  def cache_key
    "site_uploads/#{var}"
  end

  def clear_cache
    Rails.cache.delete(cache_key)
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

    if (original = file.queued_for_write[:original])
      width, height = FastImage.size(original.path)
      self.meta = { width:, height: }
    end

    now = Time.now.utc
    if new_record?
      row = self.class.write(INSERT_LABEL) do |db|
        SiteUploadQueries::Insert.call(
          db, blurhash:, file_content_type:, file_file_name:, file_file_size:, file_updated_at:,
              meta: self[:meta], var: var.to_s, created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        SiteUploadQueries::Update.call(
          db, id:, blurhash:, file_content_type:, file_file_name:, file_file_size:, file_updated_at:,
              meta: self[:meta], var: var.to_s, updated_at: now
        )
      end
    end
    self.updated_at = row.updated_at
    @new_record = false
    file.save if file.dirty?
    clear_cache
    self
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    update(attributes) || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def destroy
    return if new_record? || @destroyed

    file.destroy
    self.class.write(DELETE_LABEL) { |db| SiteUploadQueries::Delete.call(db, id:) }
    @destroyed = true
    clear_cache
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'SiteUpload was not destroyed')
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

  def mark_persisted!
    @new_record = false
  end

  def validate_var_uniqueness
    return if var.blank?

    exists = if new_record?
               self.class.read { |db| SiteUploadQueries::ExistsByVar.call(db, var: var.to_s) }
             else
               self.class.read { |db| SiteUploadQueries::ExistsByVarExcept.call(db, var: var.to_s, except_id: id.to_i) }
             end
    errors.add(:var, :taken) if exists
  end
end
