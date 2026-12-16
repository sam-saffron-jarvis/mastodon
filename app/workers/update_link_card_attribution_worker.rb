# frozen_string_literal: true

class UpdateLinkCardAttributionWorker
  include Sidekiq::IterableJob

  def build_enumerator(account_id, cursor:)
    @owner = AccountProfiles::Attribution.owner(account_id)
    return unless @owner

    AccountProfiles::Attribution.batches(@owner.id, after_id: cursor.to_i)
  end

  def each_iteration(candidates, _account_id)
    AccountProfiles::Attribution.promote_batch(candidates, account_id: @owner.id, domains: @owner.domains)
  end
end
