# frozen_string_literal: true

module NativeTimeline
  # Sanitize reuses a mutable transformer environment, so share instances
  # within a response, never across requests or Puma threads.
  class Html
    # In this subset HTML5 parsing/serialization cannot change any bytes:
    # printable ASCII text without delimiters/entities, optionally wrapped in
    # bare, balanced paragraphs. Everything else still runs the stock sanitizer.
    STRICT_IDENTITY = /\A(?:(?:[ -%\x27-;=\x3f-~])++|(?:<p>[ -%\x27-;=\x3f-~]*+<\/p>)++)\z/

    def strict(text)
      return '' if text.blank?
      return text if text.ascii_only? && STRICT_IDENTITY.match?(text)

      (@strict ||= Sanitize.new(Sanitize::Config::MASTODON_STRICT)).fragment(text)
    rescue ArgumentError
      ''
    end

    def oembed(text)
      return '' if text.nil? || text.empty?

      (@oembed ||= Sanitize.new(Sanitize::Config::MASTODON_OEMBED)).fragment(text)
    end
  end
end
