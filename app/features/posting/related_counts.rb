# frozen_string_literal: true

module Posting::RelatedCounts
  def self.add(status, pending_quote:)
    increment(status.reblog, reblogs_delta: 1) if !pending_quote && status.reblog?
    increment(status.thread, replies_delta: 1) if status.in_reply_to_id && status.distributable?
  end

  def self.remove(db, status)
    if status.reblog_of_id
      Posting::Queries::DecrementStatusStatCount.call(db, status_id: status.reblog_of_id, replies_delta: 0, reblogs_delta: 1)
      status.loaded_reblog&.reset_status_stat
    end
    if status.in_reply_to_id && status.distributable?
      Posting::Queries::DecrementStatusStatCount.call(db, status_id: status.in_reply_to_id, replies_delta: 1, reblogs_delta: 0)
      status.loaded_thread&.reset_status_stat
    end
  end

  # Each increment is a separate post-commit write. No stat needs to be
  # loaded: the statement adjusts the live tuple, including its first insert.
  def self.increment(target, replies_delta: 0, reblogs_delta: 0)
    return unless target&.persisted?

    Mastodon::Persistence.with_pg_errors do
      Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        Posting::Queries::IncrementStatusStatCount.call(db, status_id: target.id, replies_delta:, reblogs_delta:)
      end
    end
    target.reset_status_stat
  end
  private_class_method :increment
end
