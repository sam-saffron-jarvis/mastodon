# frozen_string_literal: true

module Quotes::Persistence
  def self.insert(db, quote)
    StatusGraphQueries::InsertQuote.call(db, **binds(quote))
  end

  def self.update(db, quote, columns:)
    StatusGraphQueries::UpdateQuote.call(db, id: quote.id, columns:, **binds(quote)).positive?
  end

  def self.touch(quote)
    Quote.write do |db|
      StatusGraphQueries::TouchQuote.call(db, id: quote.id, updated_at: Time.current.getutc.floor(6))
    end
  end

  def self.delete(db, quote)
    Notification.where(activity_type: 'Quote', activity_id: quote.id).destroy_all
    StatusGraphQueries::DeleteQuote.call(db, id: quote.id).positive?
  end

  def self.binds(quote)
    quote.attributes.symbolize_keys.except(:id).merge(
      created_at: quote.created_at.getutc.floor(6),
      updated_at: quote.updated_at.getutc.floor(6)
    )
  end
  private_class_method :binds
end
