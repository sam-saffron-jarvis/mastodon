# frozen_string_literal: true

class UpdateLinkCardAttributionWorker
  include Sidekiq::IterableJob

  def build_enumerator(account_id, cursor:)
    @account = Account.find_by(id: account_id)
    return if @account.blank?

    AccountProfiles::Attribution.batches(@account.id, after_id: cursor.to_i)
  end

  def each_iteration(candidates, account_id)
    AccountProfiles::Attribution.promote_batch(candidates, account_id: @account.id, author_account_id: account_id, domains: @account.attribution_domains)
  end
end
