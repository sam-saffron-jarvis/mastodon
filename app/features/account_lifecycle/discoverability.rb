# frozen_string_literal: true

# Provider announcements represent committed visibility changes, not attempts
# to save an account. Capture the URI and event before registering the effect.
module AccountLifecycle::Discoverability
  EVENTS = { create: 'new', update: 'update', destroy: 'delete' }.freeze

  def self.after_commit(account, action)
    return unless Mastodon::Feature.fasp_enabled?

    Account.transaction do |_db, transaction|
      announce(account, action, transaction:)
    end
  end

  def self.announce(account, action, transaction:)
    return unless Mastodon::Feature.fasp_enabled?
    return unless account.discoverable? || (action == :update && account.saved_change_to_discoverable?)

    uri = ActivityPub::TagManager.instance.uri_for(account)
    event = EVENTS.fetch(action)
    transaction.after_commit { Fasp::AnnounceAccountLifecycleEventWorker.perform_async(uri, event) }
  end
end
