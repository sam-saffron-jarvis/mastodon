# frozen_string_literal: true

module Quotes::Counter
  def self.call(status, delta)
    return unless status&.persisted?
    return if status.marked_for_destruction?

    # Match the status counter's read/modify/write contract. Use the already
    # loaded stat when present, and keep its first insert distinct from an
    # update. A concurrent first insert is not an invitation to upsert/retry.
    stat = status.status_stat
    stat.update(quotes_count: [stat.quotes_count + delta, 0].max)
  end
end
