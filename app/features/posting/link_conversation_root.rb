# frozen_string_literal: true

module Posting::LinkConversationRoot
  def self.call(status)
    return if status.reply? || status.conversation.nil? || status.conversation.parent_status_id.present?

    status.conversation.set_root!(status)
  end
end
