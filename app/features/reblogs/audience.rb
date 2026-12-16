# frozen_string_literal: true

module Reblogs::Audience
  def self.local_author_ids(status_id)
    Status.read { |db| Reblogs::Queries::LocalBoostAuthorIds.call(db, status_id:) }
  end

  def self.remote_inboxes(status_id)
    rows = Status.read { |db| Reblogs::Queries::RemoteBoostAuthorInboxes.call(db, status_id:) }
    rows.map { |row| row.shared_inbox_url.presence || row.inbox_url }
  end
end
