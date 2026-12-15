# frozen_string_literal: true

module Quotes::Creation
  def self.finish!(status, quote)
    quote.ensure_quoted_access

    if quote.quoted_status.local?
      # The pending quote and its access already exist. Recheck authorization
      # against live relationship state, but keep the original target snapshot.
      unless StatusPolicy.new(status.account, quote.quoted_status).quote?
        status.errors.add(:base, I18n.t('statuses.errors.quoted_status_not_found'))
        raise Mastodon::Persistence::RecordInvalid, status
      end

      quote.accept!
    end

    Antispam.new(status).local_preflight_check!
    Quotes::FinalSave.call(status)
  end
end
