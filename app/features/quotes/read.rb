# frozen_string_literal: true

module Quotes::Read
  def self.accepted_statuses(quoted_status_id:, viewer:, limit:, max_id:, since_id:)
    parts = []
    binds = { quoted_status_id:, limit: }
    excluded_account_ids = viewer&.excluded_from_timeline_account_ids
    if excluded_account_ids.present?
      parts << :excluded_accounts
      binds[:excluded_account_ids] = excluded_account_ids
    end
    if max_id.present?
      parts << :max_id
      binds[:max_id] = Quote.cast_id(max_id)
    end
    if since_id.present?
      parts << :since_id
      binds[:since_id] = Quote.cast_id(since_id)
    end

    Quote.read { |db| Quotes::Read::Queries::AcceptedPage.variant(*parts).call(db, **binds) }.map do |row|
      # Keep the quote and its status in one snapshot: the quote supplies the
      # pagination cursor even if the status is later filtered for this viewer.
      status = Status.instantiate(row.to_h.except(:quote_record))
      quote = Quote.instantiate(row.quote_record).preload_status(status)
      status.preload_quote(quote)
    end
  end

  def self.for_revocation!(quoted_status_id:, status_id:)
    status_id = Quote.cast_id(status_id)
    row = Quote.read { |db| Quotes::Read::Queries::ForRevocation.call(db, quoted_status_id:, status_id:) } if status_id
    raise Mastodon::Persistence::RecordNotFound unless row

    Quote.instantiate(row.to_h)
  end

  def self.accepted_authorization!(id, quoted_account_id:)
    id = Quote.cast_id(id)
    row = Quote.read { |db| Quotes::Read::Queries::AcceptedAuthorization.call(db, id:, quoted_account_id:) } if id
    raise Mastodon::Persistence::RecordNotFound unless row

    Quote.instantiate(row.to_h)
  end
end
