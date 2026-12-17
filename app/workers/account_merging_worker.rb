# frozen_string_literal: true

class AccountMergingWorker
  include Sidekiq::Worker

  sidekiq_options queue: 'pull'

  def perform(account_id)
    account = Account.find(account_id)

    return true if account.nil? || account.local?

    AccountMerge::Consolidate.duplicates_of(account).each do |duplicate|
      AccountMerge::Consolidate.call(from: duplicate, into: account)
    end
  end
end
