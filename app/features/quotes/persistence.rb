# frozen_string_literal: true

module Quotes::Persistence
  def self.insert(db, quote)
    Quotes::Queries::InsertQuote.call(db, **binds(quote))
  end

  def self.update(db, quote, columns:)
    Quotes::Queries::UpdateQuote.call(db, id: quote.id, columns:, **binds(quote)).positive?
  end

  def self.transfer_author(from_id:, into:)
    Quote.write { |db| Quotes::Queries::TransferAuthor.call(db, from_id:, into:, now: Time.current.getutc.floor(6)) }
  end

  def self.transfer_target(from_id:, into:)
    Quote.write { |db| Quotes::Queries::TransferTarget.call(db, from_id:, into:, now: Time.current.getutc.floor(6)) }
  end

  def self.touch(db, quote)
    Quotes::Queries::TouchQuote.call(db, id: quote.id, updated_at: Time.current.getutc.floor(6))
  end

  def self.delete(db, quote)
    Notification.where(activity_type: 'Quote', activity_id: quote.id).destroy_all
    Quotes::Queries::DeleteQuote.call(db, id: quote.id).positive?
  end

  def self.binds(quote)
    quote.attributes.symbolize_keys.except(:id).merge(
      created_at: quote.created_at.getutc.floor(6),
      updated_at: quote.updated_at.getutc.floor(6)
    )
  end
  private_class_method :binds
end
