# frozen_string_literal: true

module Quotes::Lifecycle
  # A new quote is counted from its state at commit. For existing records
  # only the final save's changes count, even when that save was a no-op.
  # Federation can reset approval and save the same instance again in one edit.
  def track_quote_counter(transaction, created:)
    if created
      @awaiting_create_commit = true
      transaction.after_rollback { @awaiting_create_commit = false }
      transaction.after_commit do
        @awaiting_create_commit = false
        Quotes::Counter.call(quoted_status, 1) if persisted? && accepted?
      end
    elsif !@awaiting_create_commit && !legacy? && state_previously_changed?
      version = @write_sequence
      delta = accepted? ? 1 : -1
      target = quoted_status
      transaction.after_commit { Quotes::Counter.call(target, delta) if version == @write_sequence }
    end
  end
  private :track_quote_counter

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
