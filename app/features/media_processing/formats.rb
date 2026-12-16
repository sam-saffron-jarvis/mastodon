# frozen_string_literal: true

module MediaProcessing::Formats
  IMAGE_MIME_TYPES = %w(image/jpeg image/png image/gif image/webp).freeze
  VIDEO_MIME_TYPES = %w(video/webm video/mp4 video/quicktime video/ogg).freeze
  AUDIO_MIME_TYPES = %w(audio/wave audio/wav audio/x-wav audio/x-pn-wave audio/vnd.wave audio/ogg audio/vorbis audio/mpeg audio/mp3 audio/webm audio/flac audio/aac audio/m4a audio/x-m4a audio/mp4 audio/3gpp video/x-ms-asf).freeze

  MAX_VIDEO_MATRIX_LIMIT = 8_294_400
  MAX_VIDEO_FRAME_RATE = 120
  MAX_VIDEO_FRAMES = 36_000

  VIDEO_CONVERTIBLE_MIME_TYPES = %w(video/webm video/quicktime).freeze

  BLURHASH_OPTIONS = { x_comp: 4, y_comp: 4 }.freeze

  IMAGE_STYLES = {
    original: { pixels: 8_294_400, file_geometry_parser: FastGeometryParser }.freeze,
    small: { pixels: 230_400, file_geometry_parser: FastGeometryParser, blurhash: BLURHASH_OPTIONS }.freeze,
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
  GLOBAL_CONVERT_OPTIONS = {
    all: '-quality 90 +profile "!icc,*" +set date:modify +set date:create +set date:timestamp -define jpeg:dct-method=float',
  }.freeze

  SUPPORTED_MIME_TYPES = (IMAGE_MIME_TYPES + VIDEO_MIME_TYPES + AUDIO_MIME_TYPES).freeze

  FILE = {
    styles: ->(attachment) { styles(attachment.instance.file_content_type) },
    processors: ->(instance) { processors(instance.file_content_type) },
    convert_options: GLOBAL_CONVERT_OPTIONS,
  }.freeze
  THUMBNAIL = {
    styles: THUMBNAIL_STYLES,
    processors: [:lazy_thumbnail, :blurhash_transcoder, :color_extractor],
    convert_options: GLOBAL_CONVERT_OPTIONS,
  }.freeze

  def self.type(content_type)
    if VIDEO_MIME_TYPES.include?(content_type)
      :video
    elsif AUDIO_MIME_TYPES.include?(content_type)
      :audio
    else
      :image
    end
  end

  def self.styles(content_type)
    if content_type == 'image/gif' || VIDEO_CONVERTIBLE_MIME_TYPES.include?(content_type)
      VIDEO_CONVERTED_STYLES
    elsif IMAGE_MIME_TYPES.include?(content_type)
      IMAGE_STYLES
    elsif VIDEO_MIME_TYPES.include?(content_type)
      VIDEO_STYLES
    else
      AUDIO_STYLES
    end
  end

  def self.processors(content_type)
    return [:gif_transcoder, :blurhash_transcoder] if content_type == 'image/gif'

    case type(content_type)
    when :video then [:transcoder, :blurhash_transcoder, :type_corrector]
    when :audio then [:image_extractor, :transcoder, :type_corrector]
    else [:lazy_thumbnail, :blurhash_transcoder, :type_corrector]
    end
  end
end
