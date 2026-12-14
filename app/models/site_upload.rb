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
  extend ActiveModel::Naming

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
  validate :validate_file_presence
  validate :validate_file_content_type

  class Attachment
    def initialize(record)
      @record = record
    end

    def paperclip
      @paperclip ||= begin
        adapter = Object.new
        record = @record
        adapter.define_singleton_method(:instance_read) do |key|
          if %i[blurhash meta].include?(key.to_sym) && record.respond_to?(key)
            record.public_send(key)
          else
            record.public_send("file_#{key}")
          end
        end
        adapter.define_singleton_method(:instance_write) do |key, value|
          if %i[blurhash meta].include?(key.to_sym) && record.respond_to?("#{key}=")
            record.public_send("#{key}=", value)
          else
            record.public_send("file_#{key}=", value)
          end
        end
        adapter.define_singleton_method(:var) { record.var }
        adapter.define_singleton_method(:method_missing) do |name, *args, **kwargs|
          record.respond_to?(name) ? record.public_send(name, *args, **kwargs) : super(name, *args, **kwargs)
        end
        adapter.define_singleton_method(:respond_to_missing?) do |name, include_private = false|
          record.respond_to?(name, include_private) || super(name, include_private)
        end
        options = Paperclip::Attachment.default_options.merge(
          styles: SiteUpload::STYLES[record.var.to_sym] || {},
          convert_options: { all: '-coalesce +profile "!icc,*" +set date:modify +set date:create +set date:timestamp' },
          processors: [:lazy_thumbnail, :blurhash_transcoder, :type_corrector],
          path: ':prefix_url:class/:attachment/:id_partition/:style/:filename'
        )
        Paperclip::Attachment.new(:file, adapter, options)
      rescue StandardError
        nil
      end
    end

    def assign(io)
      return if io.nil?

      @pending_io = io
      record.send(:assign_file_columns, io)
      if io.respond_to?(:path)
        size = FastImage.size(io.path.to_s) rescue nil
        record.meta = { width: size[0], height: size[1] } if size
      end
      paperclip.assign(io) if paperclip
    end

    def save
      if paperclip
        paperclip.save unless paperclip.queued_for_write.empty?
      end
    rescue StandardError => e
      Rails.logger.warn("site upload attachment save failed: #{e.class}: #{e.message}")
    end

    def destroy
      begin
        paperclip&.destroy
      rescue StandardError
        nil
      end
    end

    def url(style = :original)
      paperclip ? paperclip.url(style) : nil
    end

    def path(style = :original)
      paperclip&.path(style) || ''
    end

    def default_url
      paperclip&.default_url
    end

    def styles
      paperclip ? paperclip.styles : { original: {} }
    end

    def style_name_as_path(style)
      paperclip&.style_name_as_path(style) || "file/#{style}/#{@record.file_file_name}"
    end

    def content_type
      @record.file_content_type
    end

    def queued_for_write
      paperclip ? paperclip.queued_for_write : {}
    end

    def blank?
      @record.file_file_name.blank? && @pending_io.nil?
    end

    def present? = !blank?
    def exists? = !@record.file_file_name.blank?
    def assigned? = present?

    def instance_read(key)
      @record.public_send("file_#{key}")
    end

    def instance_write(key, value)
      @record.public_send("file_#{key}=", value)
    end

    private

    attr_reader :record
  end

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
    @file_attachment ||= Attachment.new(self)
  end

  def file=(io)
    file.destroy if io.nil?
    file.assign(io) unless io.nil?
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
    file.save if file.present? && !file.queued_for_write.empty?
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

  def assign_file_columns(io)
    filename = if io.respond_to?(:original_filename)
                 io.original_filename
               elsif io.respond_to?(:path)
                 File.basename(io.path.to_s)
               else
                 'file'
               end
    content_type = if io.respond_to?(:content_type)
                     io.content_type
                   else
                     MIME::Types.type_for(filename).first&.content_type
                   end
    self.file_file_name = filename
    self.file_content_type = content_type
    self.file_file_size = io.respond_to?(:size) ? io.size : nil
    self.file_updated_at = Time.now.utc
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

  def validate_file_presence
    return if file.present? || file_file_name.present?

    errors.add(:file, :blank)
  end

  def validate_file_content_type
    type = file_content_type.presence || file.content_type
    return if type.blank?
    return if type.match?(%r{\Aimage/.*\z})

    errors.add(:file, :invalid_content_type)
  end
end
