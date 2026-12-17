# frozen_string_literal: true

module AccountProfiles
  module Media
    LIMITS = { avatar: Account::Avatar::AVATAR_LIMIT, header: Account::Header::HEADER_LIMIT }.freeze

    module_function

    def apply(account, kind, url:, description:, skip_download:)
      remote_url = :"#{kind}_remote_url"
      account.public_send(:"#{remote_url}=", url || '') unless skip_download
      if account.public_send(remote_url).blank?
        account.public_send(:"#{kind}=", nil)
        account.public_send(:"#{remote_url}=", '')
      end
      account.public_send(:"#{kind}_description=", description || '')
    end

    def download(account, kind, url: nil)
      clear = -> { clear_failed_download(account, kind) }
      RemoteAttachmentDownload.call(url || account[:"#{kind}_remote_url"], limit: LIMITS.fetch(kind), kind:, on_failure: clear) do |io|
        account.public_send(:"#{kind}=", io)
      end
    end

    def save_with_optional_media!(account)
      account.save!
    rescue Mastodon::Persistence::RecordInvalid => e
      e.record.errors.each do |error|
        if %i(avatar avatar_content_type avatar_file_size).include?(error.attribute)
          account.avatar = nil
        elsif %i(header header_content_type header_file_size).include?(error.attribute)
          account.header = nil
        end
      end
      account.save!
    end

    def clear_failed_download(account, kind)
      filename = :"#{kind}_file_name"
      account.public_send(:"#{filename}=", nil) if account.public_send(filename).present?
    end
    private_class_method :clear_failed_download
  end
end
