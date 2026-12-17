# frozen_string_literal: true

module AccountConversations
  module Payload
    module_function

    def preload(conversations, owner)
      return if conversations.empty?

      ids = conversations.flat_map(&:participant_account_ids).uniq
      participants = Account.read { |db| HomeStatusPage.load_authors(db, ids) }
      statuses = HomeStatusPage.load_related(conversations.filter_map(&:last_status_id).uniq)
      HomeStatusPage.preload_quote_targets(HomeStatusPage.preload(statuses.values))
      HomeStatusPage.preload_render_quote_accounts(statuses.values)
      conversations.each do |conversation|
        conversation.preload_account(owner)
        conversation.preload_last_status(statuses[conversation.last_status_id])
        conversation.participant_accounts = conversation.participant_account_ids.filter_map { |id| participants[id] }
      end
    end
  end
end
