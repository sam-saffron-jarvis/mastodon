# frozen_string_literal: true

class UpdateAccountService < BaseService
  def call(account, params, raise_error: false)
    was_locked    = account.locked
    update_method = raise_error ? :update! : :update

    account.send(update_method, params).tap do |ret|
      next unless ret

      authorize_all_follow_requests(account) if was_locked && !account.locked
      AccountProfiles::VerifyLinks.enqueue(account)
      process_hashtags(account)
      if account.saved_change_to_attribution_domains?
        AccountProfiles::Attribution.refresh_recent(account_id: account.id, domains: account.attribution_domains)
      end
    end
  rescue Mastodon::DimensionsValidationError, Mastodon::StreamValidationError => e
    account.errors.add(:avatar, e.message)
    false
  end

  private

  def authorize_all_follow_requests(account)
    AuthorizeFollowWorker.push_bulk(FollowRequests.eligible_senders(account.id), limit: 1_000) do |req|
      [req.account_id, req.target_account_id]
    end
  end

  def process_hashtags(account)
    account.tags_as_strings = Extractor.extract_hashtags(account.note)
  end
end
