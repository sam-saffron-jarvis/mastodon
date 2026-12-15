# frozen_string_literal: true

class ActivityPub::VerifyQuoteService < BaseService
  def call(...)
    Quotes::Lifecycle::Verification.new.call(...)
  end
end
