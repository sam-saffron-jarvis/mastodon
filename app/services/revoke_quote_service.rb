# frozen_string_literal: true

class RevokeQuoteService < BaseService
  def call(quote)
    Quotes::Revoke.call(quote)
  end
end
