# frozen_string_literal: true

module AccountConversations::RemoveStatus
  def self.call(status)
    return unless status.direct_visibility? && status.conversation_id && status.persisted?

    # A recipient or participant list may have changed after an edit. Remove
    # from the entries that actually contain the post, not its current mentions.
    Status.write do |db|
      rows = AccountConversations::Queries::AccountConversationsContainingStatus.call(db, conversation_id: status.conversation_id, status_id: status.id)
      rows.each do |row|
        entry = AccountConversation.instantiate(row.to_h)
        remaining = entry.status_ids - [status.id]
        remaining.empty? ? entry.destroy : entry.update!(status_ids: remaining)
      end
    end
  end
end
