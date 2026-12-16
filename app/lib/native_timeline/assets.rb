# frozen_string_literal: true

module NativeTimeline
  module Assets
    # Paperclip's storage adapters only need these fields for URL interpolation.
    Record = Data.define(:id, :local, :filename, :storage_schema_version) do
      alias local? local
    end

    class Attachment < Paperclip::Attachment
      def self.default_options = Paperclip::Attachment.default_options

      def instance_read(attribute)
        case attribute
        when :file_name then instance.filename
        when :storage_schema_version then instance.storage_schema_version
        end
      end
    end

    def self.profile_urls(account, attachment)
      filename = account.public_send(:"#{attachment}_file_name") unless account.unavailable?
      options = { collection: 'accounts', attachment: attachment, id: account.id, filename: filename,
                  local: account.local?, storage_schema_version: account.public_send(:"#{attachment}_storage_schema_version") }
      original = attachment_url(**options)
      static = if !account.unavailable? && account.public_send(:"#{attachment}_content_type") == 'image/gif'
                 attachment_url(**options, style: :static, format: 'png')
               else
                 original
               end
      [original, static]
    end

    def self.compile!
      @filesystem = FilesystemAssetUrls.build(reference: method(:paperclip_attachment_url))
    end

    def self.attachment_url(**options)
      @filesystem&.url(**options) || paperclip_attachment_url(**options)
    end

    def self.paperclip_attachment_url(collection:, attachment:, id:, filename:, local:, storage_schema_version:, style: :original, format: nil)
      record = Record.new(id, local, filename, storage_schema_version)
      options = Paperclip::Attachment.default_options.slice(:url, :path).transform_values do |pattern|
        pattern.gsub(':class', collection.to_s)
      end
      options[:styles] = { style => { format: format } } if format

      full_asset_url(Attachment.new(attachment, record, options).url(style))
    end

    def self.full_asset_url(source)
      ActivityPub::TagManager.instance.full_asset_url(source)
    end
  end
end
