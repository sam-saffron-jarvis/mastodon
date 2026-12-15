# frozen_string_literal: true

module Account::FaspConcern
  def announce_fasp_after_commit(action)
    return unless Mastodon::Feature.fasp_enabled?

    Qsql.source.transaction(connection_owner: ApplicationRecord) do |_db, transaction|
      announce_fasp(action, transaction:)
    end
  end

  def announce_fasp(action, transaction:)
    return unless Mastodon::Feature.fasp_enabled?
    return unless discoverable? || (action == :update && saved_change_to_discoverable?)

    uri = ActivityPub::TagManager.instance.uri_for(self)
    event = { create: 'new', update: 'update', destroy: 'delete' }.fetch(action)
    transaction.after_commit { Fasp::AnnounceAccountLifecycleEventWorker.perform_async(uri, event) }
  end
end
