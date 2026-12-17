# frozen_string_literal: true

class VerifyAccountLinksWorker
  include Sidekiq::Worker

  sidekiq_options queue: 'default', retry: false, lock: :until_executed, lock_ttl: 1.hour.to_i

  def perform(account_id)
    AccountProfiles::VerifyLinks.call(Account.find(account_id))
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
