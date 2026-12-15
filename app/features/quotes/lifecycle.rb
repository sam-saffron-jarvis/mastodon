# frozen_string_literal: true

module Quotes::Lifecycle
  def self.saved(transaction, quote, previous_state:, created:)
    return if created ? !quote.accepted? : quote.legacy? || previous_state == quote.state_value

    delta = quote.accepted? ? 1 : -1
    transaction.after_commit { Quotes::Counter.call(quote.quoted_status, delta) }
  end

  def self.destroyed(transaction, quote)
    transaction.after_commit { Quotes::Counter.call(quote.quoted_status, -1) } if quote.accepted?
  end
end
