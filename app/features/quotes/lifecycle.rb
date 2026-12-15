# frozen_string_literal: true

module Quotes::Lifecycle
  def self.saved(transaction, quote, previous_state:, created:)
    return if created ? !quote.accepted? : quote.legacy? || previous_state == quote.state_value

    delta = quote.accepted? ? 1 : -1
    target = quote.quoted_status
    transaction.after_commit { Quotes::Counter.call(target, delta) }
  end

  def self.destroyed(transaction, quote)
    return unless quote.accepted?

    target = quote.quoted_status
    transaction.after_commit { Quotes::Counter.call(target, -1) }
  end

  def self.invalidate_parent_cache(status_id)
    return unless status_id

    Rails.cache.delete("v3:statuses/#{status_id}")
    Rails.cache.delete("statuses/show:v3:statuses/#{status_id}")
  end
end
