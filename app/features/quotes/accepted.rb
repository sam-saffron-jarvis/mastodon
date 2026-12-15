# frozen_string_literal: true

module Quotes::Accepted
  def self.count(quoted_status_id)
    Quote.read { |db| Quotes::Queries::AcceptedCount.call(db, quoted_status_id:) }
  end

  # Fan-out needs just the delivery keys, not a collection of Quote models.
  # Release the database lease before sending each batch to Sidekiq.
  def self.each_recipient_batch(quoted_status_id, limit: 1_000)
    raise ArgumentError unless limit.positive?

    query = Quotes::Queries::UpdateRecipients
    binds = { quoted_status_id:, limit: }
    loop do
      rows = Quote.read { |db| query.call(db, **binds) }
      break if rows.empty?

      yield rows
      break if rows.size < limit

      binds[:after] = rows.last.id
      query = Quotes::Queries::UpdateRecipients.variant(:after)
    end
  end
end
