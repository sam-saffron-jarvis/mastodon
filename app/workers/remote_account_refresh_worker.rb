# frozen_string_literal: true

class RemoteAccountRefreshWorker
  include Sidekiq::Worker
  include ExponentialBackoff
  include JsonLdHelper

  sidekiq_options queue: 'pull', retry: 3

  def perform(id)
    account = find_remote_account(id)
    return if account.nil?

    ActivityPub::FetchRemoteAccountService.new.call(account.uri)
  rescue Mastodon::UnexpectedResponseError => e
    response = e.response

    raise(e) unless response_error_unsalvageable?(response)
  end

  private

  def find_remote_account(raw_id)
    cast = ActiveModel::Type::Integer.new(limit: 8).cast(raw_id)
    return if cast.nil?

    row = Account.read { |db| FederationAccountQueries::FindRemoteById.call(db, id: cast) }
    row && Account.instantiate(row.account_attributes)
  end
end
