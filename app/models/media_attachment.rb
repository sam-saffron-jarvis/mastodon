# frozen_string_literal: true

# == Schema Information
#
# Table name: media_attachments
#
#  id                               :bigint(8)        not null, primary key
#  blurhash                         :string
#  description                      :text
#  file_content_type                :string
#  file_file_name                   :string
#  file_file_size                   :integer
#  file_meta                        :json
#  file_storage_schema_version      :integer
#  file_updated_at                  :datetime
#  processing                       :integer
#  remote_url                       :string           default(""), not null
#  shortcode                        :string
#  thumbnail_content_type           :string
#  thumbnail_file_name              :string
#  thumbnail_file_size              :integer
#  thumbnail_remote_url             :string
#  thumbnail_storage_schema_version :integer
#  thumbnail_updated_at             :datetime
#  type                             :integer          default("image"), not null
#  created_at                       :datetime         not null
#  updated_at                       :datetime         not null
#  account_id                       :bigint(8)
#  scheduled_status_id              :bigint(8)
#  status_id                        :bigint(8)
#
class MediaAttachment
  include StatusGraph::Record

  TYPES = %w(image gifv video unknown audio).freeze
  PROCESSING_STATES = %w(queued in_progress complete failed).freeze

  SHORTCODE_LENGTH = 19
  MAX_DESCRIPTION_LENGTH = 10_000
  MAX_DESCRIPTION_HARD_LENGTH_LIMIT = 10_000
  IMAGE_LIMIT = 16.megabytes
  VIDEO_LIMIT = 99.megabytes

  IMAGE_FILE_EXTENSIONS = %w(.jpg .jpeg .png .gif .webp).freeze
  VIDEO_FILE_EXTENSIONS = %w(.webm .mp4 .m4v .mov).freeze
  AUDIO_FILE_EXTENSIONS = %w(.ogg .oga .mp3 .wav .flac .opus .aac .m4a .3gp .wma).freeze

  IMAGE_MIME_TYPES = %w(image/jpeg image/png image/gif image/webp).freeze
  VIDEO_MIME_TYPES = %w(video/webm video/mp4 video/quicktime video/ogg).freeze
  AUDIO_MIME_TYPES = %w(audio/wave audio/wav audio/x-wav audio/x-pn-wave audio/vnd.wave audio/ogg audio/vorbis audio/mpeg audio/mp3 audio/webm audio/flac audio/aac audio/m4a audio/x-m4a audio/mp4 audio/3gpp video/x-ms-asf).freeze

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new
  J = StatusGraph::Record::JsonType.new

  attribute :id, I
  attribute :account_id, I
  attribute :status_id, I
  attribute :scheduled_status_id, I
  attribute :blurhash, ActiveModel::Type::String.new
  attribute :description, ActiveModel::Type::String.new
  attribute :file_content_type, ActiveModel::Type::String.new
  attribute :file_file_name, ActiveModel::Type::String.new
  attribute :file_file_size, ActiveModel::Type::Integer.new
  attribute :file_meta, J
  attribute :file_storage_schema_version, ActiveModel::Type::Integer.new
  attribute :file_updated_at, T
  attribute :processing, ActiveModel::Type::Integer.new
  attribute :remote_url, ActiveModel::Type::String.new, default: ''
  attribute :shortcode, ActiveModel::Type::String.new
  attribute :thumbnail_content_type, ActiveModel::Type::String.new
  attribute :thumbnail_file_name, ActiveModel::Type::String.new
  attribute :thumbnail_file_size, ActiveModel::Type::Integer.new
  attribute :thumbnail_remote_url, ActiveModel::Type::String.new
  attribute :thumbnail_storage_schema_version, ActiveModel::Type::Integer.new
  attribute :thumbnail_updated_at, T
  attribute :type, ActiveModel::Type::Integer.new, default: 0
  attribute :created_at, T
  attribute :updated_at, T

  alias_method :type_value, :type
  alias_method :type_value=, :type=
  alias_method :processing_value, :processing
  alias_method :processing_value=, :processing=

  def type
    TYPES[type_value || 0]
  end

  def type=(value)
    self.type_value = value.is_a?(String) || value.is_a?(Symbol) ? TYPES.index(value.to_s) : value
  end

  TYPES.each do |name|
    define_method(:"#{name}?") { type == name }
  end

  def processing
    PROCESSING_STATES[processing_value] unless processing_value.nil?
  end

  def processing=(value)
    self.processing_value = if value.nil?
                              nil
                            elsif value.is_a?(String) || value.is_a?(Symbol)
                              PROCESSING_STATES.index(value.to_s)
                            else
                              value
                            end
  end

  PROCESSING_STATES.each do |name|
    define_method(:"processing_#{name}?") { processing == name }
  end

  attr_accessor :skip_download
  attr_writer :delay_processing

  def initialize(attributes = nil, account: nil, status: nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    account = attrs.delete('account') if attrs.key?('account') && account.nil?
    status = attrs.delete('status') if attrs.key?('status') && status.nil?
    attrs['account_id'] ||= account&.id if account
    attrs['status_id'] ||= status&.id if status
    @account = account if account
    @status = status if status
    super(attrs)
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  def status=(record)
    @status = record
    self.status_id = record&.id
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def preload_account(record)
    @account = record
    self
  end

  def status
    return @status if defined?(@status)

    @status = status_id && Status.find_by(id: status_id)
  end

  def preload_status(record)
    @status = record
    self
  end

  def file
    @file ||= StatusGraph::Attachment.new(
      collection: :media_attachments, attachment: :file, record: self,
      filename: file_file_name, content_type: file_content_type, meta: file_meta,
      description: description, local: local?, storage_schema_version: file_storage_schema_version
    )
  end

  def file=(_value)
    nil
  end

  def thumbnail
    @thumbnail ||= StatusGraph::Attachment.new(
      collection: :media_attachments, attachment: :thumbnail, record: self,
      filename: thumbnail_file_name, content_type: thumbnail_content_type,
      local: local?, storage_schema_version: thumbnail_storage_schema_version
    )
  end

  def thumbnail=(_value)
    nil
  end

  def local?
    remote_url.blank?
  end

  def not_processed?
    processing.present? && !processing_complete?
  end

  def needs_redownload?
    file.blank? && remote_url.present?
  end

  def discarded?
    status&.discarded? || (status_id.present? && status.nil?)
  end

  def on_hold?
    discarded? || !!account&.suspended?
  end

  def significantly_changed?
    false
  end

  def larger_media_format?
    video_or_gifv? || audio?
  end
  alias playable_media_format? larger_media_format?

  def video_or_gifv?
    video? || gifv?
  end

  def audio_or_video?
    audio? || video?
  end

  def to_param
    shortcode.presence || id&.to_s
  end

  def focus=(point)
    return if point.blank?

    x, y = (point.is_a?(Enumerable) ? point : point.split(',')).map(&:to_f)
    meta = (file_meta || {}).to_h.with_indifferent_access.slice(:focus, :colors, :original, :small)
    meta['focus'] = { 'x' => x, 'y' => y }
    self.file_meta = meta
  end

  def focus
    x = file_meta&.dig('focus', 'x')
    y = file_meta&.dig('focus', 'y')
    return if x.nil? || y.nil?

    "#{x},#{y}"
  end

  def delay_processing?
    @delay_processing && larger_media_format?
  end

  def delay_processing_for_attachment?(attachment_name)
    delay_processing? && attachment_name == :file
  end

  class << self
    def identified(identifier)
      identifier.size == SHORTCODE_LENGTH ? find_by!(shortcode: identifier) : find(identifier)
    end

    def supported_mime_types
      IMAGE_MIME_TYPES + VIDEO_MIME_TYPES + AUDIO_MIME_TYPES
    end

    def supported_file_extensions
      IMAGE_FILE_EXTENSIONS + VIDEO_FILE_EXTENSIONS + AUDIO_FILE_EXTENSIONS
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindMediaAttachment.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise ActiveRecord::RecordNotFound, "Couldn't find MediaAttachment with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:shortcode]
        row = read { |db| StatusGraphQueries::MediaAttachmentByShortcode.call(db, shortcode: attrs[:shortcode]) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      super
    end

    def for_status_ids(ids)
      return [] if ids.empty?

      read { |db| StatusGraphQueries::MediaForStatusIds.call(db, ids: ids) }.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:status_id]
        ids = Array(attrs[:status_id]).compact
        return for_status_ids(ids)
      end
      if attrs.keys == [:account_id]
        return read { |db| StatusGraphQueries::MediaForAccount.call(db, account_id: attrs[:account_id]) }
          .map { |row| instantiate(row.to_h.stringify_keys) }
      end

      raise ArgumentError, "Unsupported MediaAttachment condition: #{attributes.inspect}"
    end

    def attach_to_status(ids, status_id)
      ids = Array(ids).compact.map(&:to_i)
      return [] if ids.empty?

      write do |db|
        StatusGraphQueries::AttachMediaAttachmentsByIds.call(db, ids: ids, status_id: status_id, updated_at: Time.now.utc.floor(6))
      end
      ids
    end

    def for_update(account_id:, status_id:, ids:)
      ids = Array(ids).compact.map(&:to_i)
      return [] if ids.empty?

      read do |db|
        StatusGraphQueries::AccountMediaForUpdate.call(db, account_id: account_id, status_id: status_id, ids: ids)
      end.map { |row| instantiate(row.to_h.stringify_keys) }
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

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    self.remote_url ||= ''
    self.type_value = 0 if self[:type].nil?
    self.processing = :complete if self[:processing].nil?
    return false if validate && !valid?

    binds = {
      account_id: account_id, status_id: status_id, scheduled_status_id: scheduled_status_id,
      blurhash: blurhash, description: description, file_content_type: file_content_type,
      file_file_name: file_file_name, file_file_size: file_file_size,
      file_meta: file_meta, file_storage_schema_version: file_storage_schema_version,
      file_updated_at: file_updated_at&.getutc&.floor(6), processing: processing_value,
      remote_url: remote_url || '', shortcode: shortcode, thumbnail_content_type: thumbnail_content_type,
      thumbnail_file_name: thumbnail_file_name, thumbnail_file_size: thumbnail_file_size,
      thumbnail_remote_url: thumbnail_remote_url,
      thumbnail_storage_schema_version: thumbnail_storage_schema_version,
      thumbnail_updated_at: thumbnail_updated_at&.getutc&.floor(6), type: type_value,
      created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6),
    }
    row = if new_record?
            self.class.write { |db| StatusGraphQueries::InsertMediaAttachment.call(db, **binds) }
          else
            self.class.write { |db| StatusGraphQueries::UpdateMediaAttachment.call(db, id: id, **binds.except(:created_at)) }
          end
    row&.to_h&.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    mark_persisted
    Rails.cache.delete("v3:statuses/#{status_id}") if status_id
    true
  rescue PG::Error => e
    translated = StatusGraph::Record::PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
    raise translated, "#{e.class}: #{e.message}" if translated

    raise
  end

  def save!(**)
    raise ActiveRecord::RecordInvalid, self unless save(**)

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
    self.class.write { |db| StatusGraphQueries::DeleteMediaAttachment.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end
end
