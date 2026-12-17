# frozen_string_literal: true

module NativeTimeline
  # An opt-in shortcut for the stock filesystem layout only. A nil result is a
  # request to use the existing Paperclip adapter, not a missing attachment.
  class FilesystemAssetUrls
    SYSTEM_PATH = '/system/:prefix_url:class/:attachment/:id_partition/:style/:filename'
    DEFAULT_URL = '/:attachment/:style/missing.png'
    SAFE_FILENAME = /\A[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*\z/
    ATTACHMENTS = {
      'accounts' => { avatar: 'avatars', header: 'headers' }.freeze,
      'custom_emojis' => { image: 'images' }.freeze,
      'media_attachments' => { file: 'files', thumbnail: 'thumbnails' }.freeze,
      'preview_cards' => { image: 'images' }.freeze,
    }.freeze

    # Use the real native adapter (which needs no models or DB connection).
    # Stock endpoints are compared separately by the end-to-end parity gate.
    PROBES = [
      [:accounts, :avatar, 1_234, 'profile.PIC.gif', true, nil, :original, nil].freeze,
      [:accounts, :avatar, 1_234, 'profile.PIC.gif', true, nil, :static, 'png'].freeze,
      [:accounts, :header, 999_999_999, nil, false, 1, :original, nil].freeze,
      [:accounts, :header, 999_999_999, nil, false, 1, :static, 'png'].freeze,
      [:custom_emojis, :image, 1_000_000_000, 'emoji.webp', false, 0, :static, 'png'].freeze,
      [:media_attachments, :file, 1_234_567_890_123, 'test.clip.mp4', false, 1, :small, 'png'].freeze,
      [:media_attachments, :file, 123_456_789_012_345_678, 'test_image-1.JPG', true, 1, :small, nil].freeze,
      [:media_attachments, :file, 1, nil, true, nil, :original, nil].freeze,
      [:media_attachments, :thumbnail, 9_223_372_036_854_775_807, 'thumb.jpg', false, 2, :original, nil].freeze,
      ['preview_cards', :image, 42, 'no_extension', false, 1, :original, nil].freeze,
    ].freeze

    def self.build(reference:)
      return unless standard_filesystem?

      tag_manager = ActivityPub::TagManager.instance
      host = URI.parse(tag_manager.asset_host)
      return unless host.is_a?(URI::HTTP) && host.host.present? && host.userinfo.nil? &&
                    (host.path.empty? || host.path == '/') && host.query.nil? && host.fragment.nil?

      # Normalize the origin using the same URI implementation as RoutingHelper.
      candidate = new(URI.join(host, '/').to_s.delete_suffix('/')).freeze
      valid = PROBES.all? do |collection, attachment, id, filename, local, storage_schema_version, style, format|
        options = { collection:, attachment:, id:, filename:, local:, storage_schema_version:, style:, format: }
        actual = candidate.url(**options)
        actual && actual == reference.call(**options)
      end
      candidate if valid
    rescue StandardError
      # A failed boot probe must leave the experiment disabled, not break boot.
      nil
    end

    def self.standard_filesystem?
      options = Paperclip::Attachment.default_options
      return false unless options.values_at(:storage, :url, :default_url, :default_style, :escape_url, :use_timestamp) ==
                          [:filesystem, SYSTEM_PATH, DEFAULT_URL, :original, true, false]

      # PAPERCLIP_ROOT_PATH moves files on disk, not the public /system URL.
      root = Rails.configuration.x.file_storage_root_path
      return false unless root.present? && options[:path] == File.join(root, ':prefix_path:class/:attachment/:id_partition/:style/:filename')

      return false unless options[:interpolator] == Paperclip::Interpolations && options[:url_generator] == Paperclip::UrlGenerator && options[:styles] == {}
      return false if Rails.configuration.action_controller.asset_host || ActivityPub::TagManager.instance.use_storage?

      config = ActionController::Base.helpers.config
      !config.asset_host && !config.relative_url_root
    end
    private_class_method :standard_filesystem?

    def initialize(origin)
      @origin = origin.freeze
    end

    def url(collection:, attachment:, id:, filename:, local:, storage_schema_version:, style: :original, format: nil)
      collection = collection.to_s
      directory = ATTACHMENTS[collection]&.[](attachment)
      return unless directory && supported_style?(collection, attachment, style, format)
      return "#{@origin}/#{directory}/#{style}/missing.png" if filename.nil?
      return unless id.is_a?(Integer) && id >= 0 && (local == true || local == false)
      return unless storage_schema_version.nil? || storage_schema_version.is_a?(Integer)
      return unless filename.is_a?(String) && filename.ascii_only? && SAFE_FILENAME.match?(filename)

      prefix = 'cache/' if !local && storage_schema_version && storage_schema_version >= 1
      filename = "#{File.basename(filename, '.*')}.#{format}" if format
      "#{@origin}/system/#{prefix}#{collection}/#{directory}/#{partition(id)}/#{style}/#{filename}"
    end

    private

    def supported_style?(collection, attachment, style, format)
      case style
      when :original then format.nil?
      when :small then attachment == :file && (format.nil? || format == 'png')
      when :static then (collection == 'accounts' || collection == 'custom_emojis') && format == 'png'
      end
    end

    def partition(id)
      digits = id.to_s.rjust(id < 1_000_000_000 ? 9 : 12, '0')
      # Paperclip groups from the left and drops any incomplete final group.
      remainder = digits.size % 3
      digits.slice!(-remainder, remainder) unless remainder.zero?
      index = digits.size - 3
      while index.positive?
        digits.insert(index, '/')
        index -= 3
      end
      digits
    end
  end
end
