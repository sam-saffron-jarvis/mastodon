# frozen_string_literal: true

module RemoteAttachmentDownload
  def self.call(url, limit:, kind:, suppress_http_errors: false, on_failure:)
    return if url.blank?

    begin
      parsed = Addressable::URI.parse(url).normalize
    rescue Addressable::URI::InvalidURIError
      return
    end
    return unless %w(http https).include?(parsed.scheme) && parsed.host.present?

    begin
      Request.new(:get, url).perform do |response|
        raise Mastodon::UnexpectedResponseError, response unless (200...300).cover?(response.code)

        yield ResponseWithLimit.new(response, limit)
      end
    rescue Mastodon::UnexpectedResponseError, *Mastodon::HTTP_CONNECTION_ERRORS => e
      Rails.logger.debug { "Error fetching remote #{kind}: #{e}" }
      on_failure.call
      raise unless suppress_http_errors
    rescue Paperclip::Errors::NotIdentifiedByImageMagickError, Addressable::URI::InvalidURIError, Mastodon::HostValidationError, Mastodon::LengthValidationError, Paperclip::Error, Mastodon::DimensionsValidationError, Mastodon::StreamValidationError => e
      Rails.logger.debug { "Error fetching remote #{kind}: #{e}" }
      on_failure.call
    end
  end
end
