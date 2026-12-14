# frozen_string_literal: true

require 'uri'

module StatusGraph
  # Read-only attachment facade for plain models. It answers the Paperclip
  # methods the serializers and presenters call and delegates URL generation to
  # the existing NativeTimeline asset adapter (filesystem fast path, Paperclip
  # interpolation fallback).
  class Attachment
    attr_reader :collection, :attachment, :record, :filename, :content_type, :meta, :description

    def initialize(collection:, attachment:, record:, filename:, content_type:, meta: nil, description: nil, local:, storage_schema_version: nil)
      @collection = collection.to_sym
      @attachment = attachment.to_sym
      @record = record
      @filename = filename
      @content_type = content_type
      @meta = meta
      @description = description
      @local = local
      @storage_schema_version = storage_schema_version
    end

    def local? = @local

    def present? = !filename.nil? && !filename.empty?
    def blank? = !present?

    def url(style = :original)
      style = style.to_sym
      format = nil
      format = 'png' if collection == :custom_emojis && style == :static
      format = 'png' if collection == :media_attachments && attachment == :file && style == :small && gif_or_video?
      NativeTimeline::Assets.attachment_url(
        collection:, attachment:, id: record.id, filename:, local: @local,
        storage_schema_version: @storage_schema_version, style:, format:
      )
    end

    def path(style = :original)
      record = NativeTimeline::Assets::Record.new(id: @record.id, local: @local, filename: filename, storage_schema_version: @storage_schema_version)
      options = Paperclip::Attachment.default_options.slice(:url, :path).transform_values do |pattern|
        pattern.gsub(':class', collection.to_s)
      end
      NativeTimeline::Assets::Attachment.new(attachment, record, options).path(style)
    end

    def styles
      if collection == :media_attachments && attachment == :file
        { original: {}, small: {} }
      else
        {}
      end
    end

    def queued_for_write = {}
    def instance_read(attribute) = attribute.to_sym == :meta ? meta : nil
    def instance_write(*) = nil

    private

    def gif_or_video?
      %w(image/gif video/webm video/mp4 video/quicktime video/ogg).include?(content_type)
    end
  end
end
