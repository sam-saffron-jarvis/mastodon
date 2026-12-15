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
  include ActiveSupport::Callbacks
  include Paperclip::Callbacks
  include Paperclip::Validators
  include Attachmentable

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

  MAX_VIDEO_MATRIX_LIMIT = 8_294_400
  MAX_VIDEO_FRAME_RATE = 120
  MAX_VIDEO_FRAMES = 36_000

  META_KEYS = %i(focus colors original small).freeze
  IMAGE_CONVERTIBLE_MIME_TYPES = [].freeze
  VIDEO_CONVERTIBLE_MIME_TYPES = %w(video/webm video/quicktime).freeze

  BLURHASH_OPTIONS = { x_comp: 4, y_comp: 4 }.freeze

  IMAGE_STYLES = {
    original: { pixels: 8_294_400, file_geometry_parser: FastGeometryParser }.freeze,
    small: { pixels: 230_400, file_geometry_parser: FastGeometryParser, blurhash: BLURHASH_OPTIONS }.freeze,
  }.freeze

  IMAGE_CONVERTED_STYLES = {
    original: { format: 'jpeg', content_type: 'image/jpeg' }.merge(IMAGE_STYLES[:original]).freeze,
    small: { format: 'jpeg' }.merge(IMAGE_STYLES[:small]).freeze,
  }.freeze

  VIDEO_FORMAT = {
    format: 'mp4',
    content_type: 'video/mp4',
    vfr_frame_rate_threshold: MAX_VIDEO_FRAME_RATE,
    convert_options: {
      output: {
        'loglevel' => 'fatal',
        'preset' => 'veryfast',
        'movflags' => 'faststart',
        'pix_fmt' => 'yuv420p',
        'vf' => 'crop=floor(iw/2)*2:floor(ih/2)*2',
        'c:v' => 'h264',
        'c:a' => 'aac',
        'b:a' => '192k',
        'map_metadata' => '-1',
        'frames:v' => MAX_VIDEO_FRAMES,
      }.freeze,
    }.freeze,
  }.freeze

  VIDEO_PASSTHROUGH_OPTIONS = {
    video_codecs: ['h264'].freeze,
    audio_codecs: ['aac', nil].freeze,
    colorspaces: ['yuv420p', 'yuvj420p'].freeze,
    options: {
      format: 'mp4',
      convert_options: {
        output: {
          'loglevel' => 'fatal',
          'map_metadata' => '-1',
          'movflags' => 'faststart',
          'c:v' => 'copy',
          'c:a' => 'copy',
        }.freeze,
      }.freeze,
    }.freeze,
  }.freeze

  VIDEO_STYLES = {
    small: {
      convert_options: {
        output: {
          'loglevel' => 'fatal',
          :vf => 'scale=\'min(640\, iw):min(640\, ih)\':force_original_aspect_ratio=decrease',
        }.freeze,
      }.freeze,
      format: 'png',
      time: 0,
      file_geometry_parser: FastGeometryParser,
      blurhash: BLURHASH_OPTIONS,
    }.freeze,
    original: VIDEO_FORMAT.merge(passthrough_options: VIDEO_PASSTHROUGH_OPTIONS).freeze,
  }.freeze

  AUDIO_STYLES = {
    original: {
      format: 'mp3',
      content_type: 'audio/mpeg',
      convert_options: { output: { 'loglevel' => 'fatal', 'q:a' => 2 }.freeze }.freeze,
    }.freeze,
  }.freeze

  VIDEO_CONVERTED_STYLES = {
    small: VIDEO_STYLES[:small].freeze,
    original: VIDEO_FORMAT.freeze,
  }.freeze

  THUMBNAIL_STYLES = { original: IMAGE_STYLES[:small].freeze }.freeze
  DEFAULT_STYLES = [:original].freeze
  GLOBAL_CONVERT_OPTIONS = {
    all: '-quality 90 +profile "!icc,*" +set date:modify +set date:create +set date:timestamp -define jpeg:dct-method=float',
  }.freeze

  FILE_OPTIONS = {
    styles: ->(attachment) { attachment.instance.file_styles(attachment) },
    processors: ->(instance) { instance.file_processors(instance) },
    convert_options: GLOBAL_CONVERT_OPTIONS,
  }.freeze
  THUMBNAIL_OPTIONS = {
    styles: THUMBNAIL_STYLES,
    processors: [:lazy_thumbnail, :blurhash_transcoder, :color_extractor],
    convert_options: GLOBAL_CONVERT_OPTIONS,
  }.freeze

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



  class Collection
    include Enumerable

    def initialize(account_id: nil, conditions: {}, scopes: [])
      @account_id = account_id
      @conditions = conditions.dup
      @scopes = scopes
    end

    def attached = with_scope(:attached)
    def unattached = with_scope(:unattached)
    def local = with_scope(:local)
    def remote = with_scope(:remote)
    def cached = remote.with_scope(:cached)
    def without_local_interaction = with_scope(:without_local_interaction)
    def created_before(time) = where(created_at: ...time)
    def updated_before(time) = where(updated_before: time)
    def after_id(id) = where(after_id: id)
    def by_account_domain(domain) = where(domain: TagManager.instance.normalize_domain(domain))

    def with_scope(scope)
      Collection.new(account_id: @account_id, conditions: @conditions, scopes: @scopes | [scope])
    end

    def identified(identifier)
      identifier.size == SHORTCODE_LENGTH ? find_by!(shortcode: identifier) : find(identifier)
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      attrs[:account_id] = attrs.delete(:account) if attrs.key?(:account) && !attrs.key?(:account_id)
      if @account_id && attrs.key?(:account_id)
        attrs[:id] = [] unless cast_record_id(attrs.delete(:account_id)) == @account_id
      end
      if @conditions.key?(:id) && attrs.key?(:id)
        old_ids = Array(@conditions[:id]).filter_map { |id| cast_record_id(id) }
        attrs[:id] = Array(attrs[:id]).filter_map { |id| cast_record_id(id) } & old_ids
      end
      Collection.new(account_id: @account_id, conditions: @conditions.merge(attrs), scopes: @scopes)
    end

    def to_a
      @to_a ||= load_records
    end

    def sum(column)
      name = column.to_s
      raise ArgumentError, "Unsupported media size column: #{column}" unless %w(file_file_size thumbnail_file_size).include?(name)

      run_query(MediaAttachmentQueries::Sums).public_send(name)
    end

    private

    def load_records(limit: nil, after_id: nil)
      run_query(MediaAttachmentQueries::Records, limit: limit, after_id: after_id).map { |row| MediaAttachment.instantiate(row.to_h) }
    end

    def run_query(query, limit: nil, after_id: nil)
      parts = @scopes.dup
      binds = {}
      if @account_id
        parts << :account_id
        binds[:account_id] = @account_id
      end
      @conditions.each do |key, value|
        case key
        when :account_id, :scheduled_status_id
          if value.nil?
            parts << (key == :account_id ? :account_null : :scheduled_status_null)
          else
            parts << key
            binds[key] = cast_record_id(value)
          end
        when :status_id
          if value.nil?
            parts << :status_null
          else
            parts << :status_id
            binds[:status_ids] = Array(value).filter_map { |status_id| cast_record_id(status_id) }.uniq
          end
        when :shortcode
          parts << :shortcode
          binds[:shortcode] = value
        when :id
          parts << :ids
          binds[:ids] = Array(value).filter_map { |id| cast_record_id(id) }.uniq
        when :domain
          parts << :domain
          binds.merge!(domain: value, suffix: ".#{value}")
        when :created_at
          raise ArgumentError, 'Media creation time must be a range' unless value.is_a?(Range)

          if value.begin
            parts << :created_after
            binds[:created_after] = value.begin.getutc.floor(6)
          end
          if value.end
            parts << :created_before
            end_time = value.end.getutc.floor(6)
            binds[:created_before] = value.exclude_end? ? end_time : end_time + Rational(1, 1_000_000)
          end
        when :updated_before
          parts << :updated_before
          binds[:updated_before] = value.getutc.floor(6)
        when :after_id
          after_id = [after_id, value].compact.max
        else
          raise ArgumentError, "Unsupported MediaAttachment condition: #{key.inspect}"
        end
      end
      if after_id
        parts << :after_id
        binds[:after_id] = after_id
      end
      if limit
        parts << :batch
        binds[:limit] = limit
      end
      query = query.variant(*parts) unless parts.empty?
      MediaAttachment.read { |db| query.call(db, **binds) }
    end

    def cast_record_id(value)
      MediaAttachment.cast_id(value.respond_to?(:id) ? value.id : value)
    end

    public

    alias to_ary to_a
    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end
    def empty? = to_a.empty?
    def exists?(conditions = nil)
      case conditions
      when nil then !empty?
      when Hash then !where(conditions).empty?
      else !where(id: conditions).empty?
      end
    end
    def any?(*a, &b) = to_a.any?(*a, &b)
    def size = to_a.size
    alias length size
    def count(*args, &block)
      return to_a.count(*args, &block) if args.any? || block

      run_query(MediaAttachmentQueries::Count)
    end
    def first(count = nil)
      return load_records(limit: count.to_i) unless count.nil?

      load_records(limit: 1).first
    end
    alias take first

    def last(*) = to_a.last(*)
    def [](index) = to_a[index]
    def find(id)
      cast = MediaAttachment.cast_id(id)
      row = if cast
              where(id: cast).to_a.first
            end
      row || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find MediaAttachment with 'id'=#{id.inspect}")
    end
    def find_by(attributes = {})
      where(attributes).to_a.first
    end
    def find_by!(attributes = {})
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find MediaAttachment with #{attributes.inspect}")
    end
    def find_each(batch_size: 1000)
      return enum_for(:find_each, batch_size: batch_size) unless block_given?

      find_in_batches(batch_size: batch_size) { |batch| batch.each { |record| yield record } }
    end
    def find_in_batches(batch_size: 1000)
      return enum_for(:find_in_batches, batch_size: batch_size) unless block_given?

      after_id = nil
      loop do
        batch = load_records(limit: batch_size, after_id: after_id)
        break if batch.empty?

        after_id = batch.last.id
        yield batch
        break if batch.size < batch_size
      end
    end
    def in_batches(of: 1000, &block)
      return enum_for(:in_batches, of:) unless block

      find_in_batches(batch_size: of, &block)
    end
    def includes(*) = self
    def preload(*) = self
    def references(*) = self
    def order(*) = self
    def reorder(*) = self
    def unscoped = self
    def pluck(*columns)
      to_a.map { |record| columns.size == 1 ? record.public_send(columns.first) : columns.map { |c| record.public_send(c) } }
    end
    def destroy_all
      to_a.each(&:destroy)
      []
    end
    def update_all(attributes)
      attrs = attributes.to_h.symbolize_keys
      query = if attrs == { shortcode: nil }
                MediaAttachmentQueries::ClearShortcodes
              elsif attrs == CACHED_FILE_ATTRIBUTES
                MediaAttachmentQueries::ClearCachedFiles
              else
                raise ArgumentError, "Unsupported media batch update: #{attrs.keys.inspect}"
              end
      write_ids(query)
    end
    def delete_all = write_ids(MediaAttachmentQueries::DeleteMany)

    CACHED_FILE_ATTRIBUTES = %i(file_file_name file_content_type file_file_size file_updated_at
                                thumbnail_file_name thumbnail_content_type thumbnail_file_size thumbnail_updated_at).index_with(nil).freeze
    private_constant :CACHED_FILE_ATTRIBUTES

    def write_ids(query)
      ids = to_a.map(&:id)
      return 0 if ids.empty?

      MediaAttachment.write { |db| query.call(db, ids: ids) }
    end
    private :write_ids

    def new(attributes = {})
      attrs = attributes.to_h.transform_keys(&:to_sym)
      attrs[:account_id] ||= @account_id if @account_id
      MediaAttachment.new(attrs)
    end
    alias build new
    def create(attributes = {})
      new(attributes).tap(&:save)
    end
    def create!(attributes = {})
      new(attributes).tap(&:save!)
    end
  end

  Paperclip::AttachmentRegistry.register(self, :file, FILE_OPTIONS)
  Paperclip::AttachmentRegistry.register(self, :thumbnail, THUMBNAIL_OPTIONS)

  def self.attachment_definitions = Paperclip::AttachmentRegistry.definitions_for(self)

  define_paperclip_callbacks :post_process, :file_post_process, :file_validate, :thumbnail_post_process, :thumbnail_validate
  prepare_attachment_before_validation :file
  prepare_attachment_before_validation :thumbnail
  before_file_validate :classify_file
  before_file_validate :check_video_dimensions
  after_post_process :set_meta

  validates_attachment_content_type :file, content_type: IMAGE_MIME_TYPES + VIDEO_MIME_TYPES + AUDIO_MIME_TYPES
  validates_attachment_size :file, less_than: ->(media) { media.larger_media_format? ? VIDEO_LIMIT : IMAGE_LIMIT }
  validates_media_type_spoof_detection :file, if: -> { @file_attachment&.dirty? }
  validates_attachment_content_type :thumbnail, content_type: IMAGE_MIME_TYPES
  validates_attachment_size :thumbnail, less_than: IMAGE_LIMIT
  validates_media_type_spoof_detection :thumbnail, if: -> { @thumbnail_attachment&.dirty? }
  validate do
    @file_attachment&.send(:flush_errors)
    @thumbnail_attachment&.send(:flush_errors)
  end

  def self.combined_media_file_size
    table = Arel::Table.new(:media_attachments)
    Arel::Nodes::Grouping.new(
      Arel::Nodes::Addition.new(
        Arel::Nodes::NamedFunction.new('COALESCE', [table[:file_file_size], Arel::Nodes.build_quoted(0)]),
        Arel::Nodes::NamedFunction.new('COALESCE', [table[:thumbnail_file_size], Arel::Nodes.build_quoted(0)])
      )
    )
  end

  def initialize(attributes = nil, account: nil, status: nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    account = attrs.delete('account') if attrs.key?('account') && account.nil?
    status = attrs.delete('status') if attrs.key?('status') && status.nil?
    file_io = attrs.delete('file') if attrs.key?('file')
    thumbnail_io = attrs.delete('thumbnail') if attrs.key?('thumbnail')
    @delay_processing = !!attrs.delete('delay_processing') if attrs.key?('delay_processing')
    @type_explicitly_set = attrs.key?('type')
    attrs['account_id'] ||= account&.id if account
    @account = account if account
    super(attrs)
    self.status = status if status
    self.file = file_io if file_io
    self.thumbnail = thumbnail_io if thumbnail_io
  end

  def file
    @file_attachment ||= Paperclip::Attachment.new(:file, self, FILE_OPTIONS)
  end

  def file=(io)
    io.nil? ? clear_attachment(:file) : file.assign(io)
    @file_assigned = true
  end

  def thumbnail
    @thumbnail_attachment ||= Paperclip::Attachment.new(:thumbnail, self, THUMBNAIL_OPTIONS)
  end

  def thumbnail=(io)
    io.nil? ? clear_attachment(:thumbnail) : thumbnail.assign(io)
    @thumbnail_assigned = true
  end

  def download_file!(url = nil)
    url ||= remote_url
    return if url.blank?

    begin
      parsed_url = Addressable::URI.parse(url).normalize
    rescue Addressable::URI::InvalidURIError
      return
    end
    return unless %w(http https).include?(parsed_url.scheme) && parsed_url.host.present?

    begin
      Request.new(:get, url).perform do |response|
        raise Mastodon::UnexpectedResponseError, response unless (200...300).cover?(response.code)

        self.file = ResponseWithLimit.new(response, VIDEO_LIMIT)
      end
    rescue Mastodon::UnexpectedResponseError, *Mastodon::HTTP_CONNECTION_ERRORS => e
      Rails.logger.debug { "Error fetching remote file: #{e}" }
      clear_attachment(:file) if file_file_name.present?
      raise e unless skip_download
    rescue Paperclip::Errors::NotIdentifiedByImageMagickError, Addressable::URI::InvalidURIError, Mastodon::HostValidationError, Mastodon::LengthValidationError, Paperclip::Error, Mastodon::DimensionsValidationError, Mastodon::StreamValidationError => e
      Rails.logger.debug { "Error fetching remote file: #{e}" }
      clear_attachment(:file) if file_file_name.present?
    end
    nil
  end

  alias reset_file! download_file!

  def download_thumbnail!(url = nil)
    url ||= thumbnail_remote_url
    return if url.blank?

    begin
      parsed_url = Addressable::URI.parse(url).normalize
    rescue Addressable::URI::InvalidURIError
      return
    end
    return unless %w(http https).include?(parsed_url.scheme) && parsed_url.host.present?

    begin
      Request.new(:get, url).perform do |response|
        raise Mastodon::UnexpectedResponseError, response unless (200...300).cover?(response.code)

        self.thumbnail = ResponseWithLimit.new(response, IMAGE_LIMIT)
      end
    rescue Mastodon::UnexpectedResponseError, *Mastodon::HTTP_CONNECTION_ERRORS => e
      Rails.logger.debug { "Error fetching remote thumbnail: #{e}" }
      clear_attachment(:thumbnail) if thumbnail_file_name.present?
    rescue Paperclip::Errors::NotIdentifiedByImageMagickError, Addressable::URI::InvalidURIError, Mastodon::HostValidationError, Mastodon::LengthValidationError, Paperclip::Error, Mastodon::DimensionsValidationError, Mastodon::StreamValidationError => e
      Rails.logger.debug { "Error fetching remote thumbnail: #{e}" }
      clear_attachment(:thumbnail) if thumbnail_file_name.present?
    end
    nil
  end

  alias reset_thumbnail! download_thumbnail!

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  def status=(record)
    @status.media_attachments.delete(self) if @status&.new_record? && !@status.equal?(record)
    @status = record
    self.status_id = record&.id
    record.preload_draft_media_attachment(self) if record&.new_record?
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account_loaded?
    instance_variable_defined?(:@account)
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
    return false unless @previous_snapshot

    %w[description thumbnail_updated_at file_meta].any? { |key| @previous_snapshot[key] != attributes[key] }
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


  def file_styles(attachment)
    if attachment.instance.file_content_type == 'image/gif' || VIDEO_CONVERTIBLE_MIME_TYPES.include?(attachment.instance.file_content_type)
      VIDEO_CONVERTED_STYLES
    elsif IMAGE_CONVERTIBLE_MIME_TYPES.include?(attachment.instance.file_content_type)
      IMAGE_CONVERTED_STYLES
    elsif IMAGE_MIME_TYPES.include?(attachment.instance.file_content_type)
      IMAGE_STYLES
    elsif VIDEO_MIME_TYPES.include?(attachment.instance.file_content_type)
      VIDEO_STYLES
    else
      AUDIO_STYLES
    end
  end

  def file_processors(instance)
    if instance.file_content_type == 'image/gif'
      [:gif_transcoder, :blurhash_transcoder]
    elsif VIDEO_MIME_TYPES.include?(instance.file_content_type)
      [:transcoder, :blurhash_transcoder, :type_corrector]
    elsif AUDIO_MIME_TYPES.include?(instance.file_content_type)
      [:image_extractor, :transcoder, :type_corrector]
    else
      [:lazy_thumbnail, :blurhash_transcoder, :type_corrector]
    end
  end

  def validate_media_constraints
    errors.add(:account_id, :blank) if account_id.nil? && account.nil?

    if local?
      errors.add(:description, :too_long, count: MAX_DESCRIPTION_LENGTH) if description.to_s.length > MAX_DESCRIPTION_LENGTH
      errors.add(:file, :blank) if file_file_name.blank? && file.queued_for_write[:original].blank?
      errors.add(:thumbnail, :present) if thumbnail_file_name.present? && !audio_or_video?
    end

  end

  def check_video_dimensions
    return unless video_or_gifv? && file.queued_for_write[:original].present?

    movie = ffmpeg_data(file.queued_for_write[:original].path)
    return unless movie.valid?

    raise Mastodon::StreamValidationError, 'Video has no video stream' if movie.width.nil? || movie.frame_rate.nil?
    raise Mastodon::DimensionsValidationError, "#{movie.width}x#{movie.height} videos are not supported" if movie.width * movie.height > MAX_VIDEO_MATRIX_LIMIT
    raise Mastodon::DimensionsValidationError, "#{movie.frame_rate.floor}fps videos are not supported" if movie.frame_rate.floor > MAX_VIDEO_FRAME_RATE
  end

  def flush_attachments
    if @file_attachment && (@file_assigned || !@file_attachment.queued_for_write.empty? || !@file_attachment.queued_for_delete.empty?)
      @file_attachment.save
    end
    @file_assigned = false
    if @thumbnail_attachment && (@thumbnail_assigned || !@thumbnail_attachment.queued_for_write.empty? || !@thumbnail_attachment.queued_for_delete.empty?)
      @thumbnail_attachment.save
    end
    @thumbnail_assigned = false
  end

  def paths_to_cache_bust
    self.class.attachment_definitions.keys.flat_map do |name|
      attachment = public_send(name)
      next [] if attachment.blank?

      (DEFAULT_STYLES | attachment.styles.keys).filter_map { |style| attachment.url(style) }
    end
  end

  def clean_attachment_files
    begin
      file.destroy if file_file_name.present? || file.queued_for_write.any?
    rescue StandardError => e
      Rails.logger.warn("media file cleanup failed: #{e.class}: #{e.message}")
    end
    begin
      thumbnail.destroy if thumbnail_file_name.present? || thumbnail.queued_for_write.any?
    rescue StandardError => e
      Rails.logger.warn("media thumbnail cleanup failed: #{e.class}: #{e.message}")
    end
  end

  def enqueue_processing
    PostProcessMediaWorker.perform_async(id) if delay_processing?
  end

  def clear_attachment(name)
    attachment = public_send(name)
    attachment.clear
    %w(file_name content_type file_size updated_at storage_schema_version).each do |suffix|
      public_send("#{name}_#{suffix}=", nil)
    end
  end

  def classify_file
    self.type = if VIDEO_MIME_TYPES.include?(file_content_type)
                  :video
                elsif AUDIO_MIME_TYPES.include?(file_content_type)
                  :audio
                else
                  :image
                end
  end

  def set_meta
    file.instance_write :meta, populate_meta
  end

  def populate_meta
    meta = (file.instance_read(:meta) || {}).with_indifferent_access.slice(*META_KEYS)
    file.queued_for_write.each do |style, queued|
      meta[style] = style == :small || image? ? image_geometry(queued) : video_metadata(queued)
    end
    meta[:small] = image_geometry(thumbnail.queued_for_write[:original]) if thumbnail.queued_for_write.key?(:original)
    meta
  end

  def image_geometry(queued)
    width, height = FastImage.size(queued.path)
    return {} if width.nil?

    { width: width, height: height, size: "#{width}x#{height}", aspect: width.to_f / height }
  end

  def video_metadata(queued)
    movie = ffmpeg_data(queued.path)
    return {} unless movie.valid?

    { width: movie.width, height: movie.height, frame_rate: movie.frame_rate, duration: movie.duration, bitrate: movie.bitrate }.compact
  end

  def ffmpeg_data(path)
    return @ffmpeg_data if @ffmpeg_path == path

    @ffmpeg_path = path
    @ffmpeg_data = VideoMetadataExtractor.new(path)
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountMediaAttachments.call(db) }
    end

    def first
      row = read { |db| StatusGraphQueries::FirstMediaAttachment.call(db) }
      row && instantiate(row.to_h)
    end

    def attached = Collection.new.attached
    def local = Collection.new.local
    def remote = Collection.new.remote
    def cached = Collection.new.cached
    def unattached = Collection.new.unattached
    def by_account_domain(domain) = Collection.new.by_account_domain(domain)
    def storage_usage = read { |db| MediaAttachmentQueries::Usage.call(db) }

    def identified(identifier)
      identifier.size == SHORTCODE_LENGTH ? find_by!(shortcode: identifier) : find(identifier)
    end

    def supported_mime_types
      IMAGE_MIME_TYPES + VIDEO_MIME_TYPES + AUDIO_MIME_TYPES
    end

    def supported_file_extensions
      IMAGE_FILE_EXTENSIONS + VIDEO_FILE_EXTENSIONS + AUDIO_FILE_EXTENSIONS
    end

    def column_names
      attribute_names
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindMediaAttachment.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find MediaAttachment with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:shortcode]
        row = read { |db| StatusGraphQueries::MediaAttachmentByShortcode.call(db, shortcode: attrs[:shortcode]) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      super
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:account_id] && attrs[:account_id].present?
        value = attrs[:account_id]
        account_id = cast_id(value.respond_to?(:id) ? value.id : value)
        return account_id ? Collection.new(account_id: account_id) : Collection.new(conditions: { id: [] })
      end

      Collection.new(conditions: attrs)
    end

    def for_status_ids(ids)
      return [] if ids.empty?

      read { |db| StatusGraphQueries::MediaForStatusIds.call(db, ids: ids) }.map { |row| instantiate(row.to_h.stringify_keys) }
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

  validate :validate_media_constraints

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now if updated_at.nil? || (persisted? && @saved_snapshot['updated_at'] == self[:updated_at])
    self.remote_url ||= ''
    if new_record?
      self.type = :unknown if file_file_name.blank? && file.queued_for_write[:original].blank? && !@type_explicitly_set
      self.processing = delay_processing? ? :queued : :complete
    elsif self[:processing].nil?
      self.processing = :complete
    end
    return false if validate && !valid?

    persist_belongs_to_records!([@account, @status])
    self.account_id = @account.id if @account&.id
    self.status_id = @status.id if @status&.id
    was_new = new_record?
    previous_snapshot = was_new ? nil : (@saved_snapshot || attributes)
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
    self.class.write do |db, transaction|
      row = if was_new
              if id
                MediaAttachmentQueries::Insert.variant(:explicit_id).call(db, **binds, id: id)
              else
                MediaAttachmentQueries::Insert.call(db, **binds)
              end
            else
              StatusGraphQueries::UpdateMediaAttachment.call(db, id: id, **binds.except(:created_at))
            end
      next false unless row

      assign_attributes(row.to_h)
      mark_persisted
      @previous_snapshot = previous_snapshot
      # The worker may pick up queued media immediately after the commit.
      # Store the source and any generated styles before making the job visible.
      flush_attachments
      if transaction.respond_to?(:after_commit)
        transaction.after_commit { enqueue_processing } if was_new && delay_processing?
        cache_key = "v3:statuses/#{status_id}" if status_id
        transaction.after_commit { Rails.cache.delete(cache_key) } if cache_key
      end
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

  COLUMN_UPDATES = {
    'account_id' => MediaAttachmentQueries::SetAccount,
    'status_id' => MediaAttachmentQueries::SetStatus,
    'description' => MediaAttachmentQueries::SetDescription,
    'file_meta' => MediaAttachmentQueries::SetMetadata,
    'processing' => MediaAttachmentQueries::SetProcessing,
    'updated_at' => MediaAttachmentQueries::SetUpdatedAt,
  }.freeze
  private_constant :COLUMN_UPDATES

  def update_column(name, value)
    raise Mastodon::Persistence::RecordNotSaved, 'Cannot update an unsaved media attachment' unless persisted?

    name = name.to_s
    query = COLUMN_UPDATES.fetch(name) { raise ArgumentError, "Unsupported MediaAttachment column: #{name.inspect}" }
    value = PROCESSING_STATES.index(value.to_s) if name == 'processing' && (value.is_a?(String) || value.is_a?(Symbol))
    cast = self.class.attribute_types.fetch(name).cast(value)
    bind = cast.is_a?(Time) || cast.is_a?(ActiveSupport::TimeWithZone) ? cast.getutc.floor(6) : cast
    row = self.class.write { |db| query.call(db, id: id, value: bind) }
    return false unless row

    self[name] = row.to_h.fetch(name.to_sym) { row.to_h.fetch(name) }
    @saved_snapshot[name] = self[name]
    remove_instance_variable(:@account) if name == 'account_id' && defined?(@account)
    remove_instance_variable(:@status) if name == 'status_id' && defined?(@status)
    true
  end

  def touch
    update_column(:updated_at, Time.now.utc)
  end

  def set_processing_state!(state)
    processing = PROCESSING_STATES.index(state.to_s)
    raise ArgumentError, "Unsupported media processing state: #{state}" unless processing

    write_processing_result(MediaAttachmentQueries::SetProcessingState, processing: processing)
  end

  def finish_processing!
    raise Mastodon::Persistence::RecordInvalid, self unless valid?

    # While the original is being transcoded, the owner can still update its
    # description, focus, or thumbnail. Merge only the processed original.
    original_metadata = file_meta.is_a?(Hash) ? file_meta.with_indifferent_access.slice(:original) : {}
    write_processing_result(MediaAttachmentQueries::CompleteProcessing,
                            processing: PROCESSING_STATES.index('complete'), type: type_value, file_file_name: file_file_name,
                            file_content_type: file_content_type, file_file_size: file_file_size,
                            file_updated_at: file_updated_at&.getutc&.floor(6), file_storage_schema_version: file_storage_schema_version,
                            original_metadata: original_metadata) do
      flush_attachments
    end
  end

  def delete
    self.class.write { |db| StatusGraphQueries::DeleteMediaAttachment.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  def destroy
    if persisted?
      paths = paths_to_cache_bust if Rails.configuration.x.cache_buster.enabled
      self.class.write do |db, transaction|
        StatusGraphQueries::DeleteMediaAttachment.call(db, id: id)
        transaction.after_commit do
          clean_attachment_files
          CacheBusterWorker.push_bulk(paths) { |path| [path] } if paths.present?
        end
      end
    end
    mark_destroyed
    self
  end
  alias destroy! destroy

  private

  def write_processing_result(query, **binds)
    self.class.write do |db, transaction|
      row = query.call(db, id: id, updated_at: Time.now.utc.floor(6), **binds)
      raise Mastodon::Persistence::RecordNotFound unless row

      yield if block_given?
      row.to_h.symbolize_keys.except(:status_id).each do |name, value|
        self[name] = value
        @saved_snapshot[name.to_s] = self[name] if @saved_snapshot
      end
      if row.status_id
        cache_key = "v3:statuses/#{row.status_id}"
        transaction.after_commit { Rails.cache.delete(cache_key) }
      end
      true
    end
  end

  def reset_association_caches_for_reload
    %i(@account @status @file_attachment @thumbnail_attachment @previous_snapshot).each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
    @file_assigned = @thumbnail_assigned = false
  end
end
