# frozen_string_literal: true

class Admin::UnsuspensionWorker
  include Sidekiq::Worker

  sidekiq_options queue: 'pull'

  def perform(account_id)
    UnsuspendAccountService.new.call(Account.find(account_id))
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
