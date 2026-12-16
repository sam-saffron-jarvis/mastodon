# frozen_string_literal: true

module Posting::DraftConversation
  # Replies to a boost join the original post's conversation. Continuations
  # by the same author still credit the account they were replying to.
  def self.prepare(status, built_root:)
    status.thread = status.thread.reblog if status.thread&.reblog?
    parent = status.thread
    status.reply = !status.in_reply_to_id.nil? || !parent.nil? unless status[:reply]

    if status.reply? && parent
      status.in_reply_to_account_id = if parent.account_id == status.account_id && parent.reply?
                                        parent.in_reply_to_account_id
                                      else
                                        parent.account_id
                                      end
      status.conversation_id ||= parent.conversation_id
    elsif status.conversation_id.nil?
      return built_root || Conversation.new
    end

    built_root
  end
end
