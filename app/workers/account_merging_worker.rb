# frozen_string_literal: true

class AccountMergingWorker
  include Sidekiq::Worker

  sidekiq_options queue: 'pull'

  def perform(account_id)
    account = Account.find(account_id)

    return true if account.nil? || account.local?

    Account.sharing_uri(account.uri).each do |duplicate|
      next if duplicate.id == account.id

      account.merge_with!(duplicate)
      duplicate.destroy
    end
  end
end
