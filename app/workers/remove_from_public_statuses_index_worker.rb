# frozen_string_literal: true

class RemoveFromPublicStatusesIndexWorker
  include Sidekiq::Worker

  def perform(account_id)
    id = Account.cast_id(account_id)
    return true if id.nil?

    indexable = AccountSearch::PublicStatuses.indexability(id)
    return true if indexable.nil?
    return if indexable

    AccountSearch::PublicStatuses.remove(id)
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
