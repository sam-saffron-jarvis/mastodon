# frozen_string_literal: true

module NativeTimeline
  # Sanitize reuses a mutable transformer environment, so share instances
  # within a response, never across requests or Puma threads.
  class Html
    def strict(text)
      return '' if text.blank?

      (@strict ||= Sanitize.new(Sanitize::Config::MASTODON_STRICT)).fragment(text)
    rescue ArgumentError
      ''
    end

    def oembed(text)
      (@oembed ||= Sanitize.new(Sanitize::Config::MASTODON_OEMBED)).fragment(text)
    end
  end
end
