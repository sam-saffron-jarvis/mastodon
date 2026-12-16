# frozen_string_literal: true

module StatusThreads
  def self.ancestors(status, viewer, limit:)
    key = "ancestors:#{status.id}"
    cached = Rails.cache.fetch(key)
    ids = if cached && cached[:limit] >= limit
            cached[:ids].last(limit)
          else
            HomeTimelineDatabase.with do |db|
              NativeStatusContextQueries::Ancestors.call(db, parent_id: status.in_reply_to_id, limit:)
            end.reverse!.tap { |path| Rails.cache.write(key, limit:, ids: path) }
          end

    StatusContextMembers.load(ids, viewer)
  end

  def self.descendants(status_id, viewer, limit:, depth: nil)
    ids = HomeTimelineDatabase.with do |db|
      NativeStatusContextQueries::Descendants.call(db, id: status_id, limit: limit&.next, depth: depth&.next)
    end
    statuses = StatusContextMembers.load(ids - [status_id], viewer)
    self_replies, other_replies = statuses.partition { |status| status.in_reply_to_account_id == status.account_id }
    self_replies + other_replies
  end
end
