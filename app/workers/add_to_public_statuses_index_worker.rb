# frozen_string_literal: true

class AddToPublicStatusesIndexWorker
  include Sidekiq::Worker
  include DatabaseHelper

  sidekiq_options queue: 'pull'

  def perform(account_id)
    id = Account.cast_id(account_id)
    return true if id.nil?

    indexable = with_primary { AccountSearch::PublicStatuses.indexability(id) }
    return true if indexable.nil?
    return unless indexable

    with_read_replica { AccountSearch::PublicStatuses.import(id) }
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
