# frozen_string_literal: true

class UpdateAccountService < BaseService
  PREVIEW_CARD_REATTRIBUTION_LIMIT = 1_000

  def call(account, params, raise_error: false)
    was_locked    = account.locked
    update_method = raise_error ? :update! : :update

    account.send(update_method, params).tap do |ret|
      next unless ret

      authorize_all_follow_requests(account) if was_locked && !account.locked
      check_links(account)
      process_hashtags(account)
      process_attribution_domains(account)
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

  def check_links(account)
    return unless account.fields.any?(&:requires_verification?)

    VerifyAccountLinksWorker.perform_async(account.id)
  end

  def process_hashtags(account)
    account.tags_as_strings = Extractor.extract_hashtags(account.note)
  end

  def process_attribution_domains(account)
    return unless account.saved_change_to_attribution_domains?

    # Recheck ownership in the update: a card may have been reassigned
    # between selecting the recent candidates and checking their domains.
    candidates = Account.read do |db|
      AccountQueries::RecentUnverifiedLinkCards.call(db, account_id: account.id, limit: PREVIEW_CARD_REATTRIBUTION_LIMIT)
    end

    ids = candidates.filter_map do |candidate|
      candidate.id if account.can_be_attributed_from?(Addressable::URI.parse(candidate.url).normalized_host)
    rescue Addressable::URI::InvalidURIError
      nil
    end

    unless ids.empty?
      Account.write do |db|
        PreviewCardAttributionQueries::UpdateAttribution.call(db, account_id: account.id, author_account_id: account.id, ids:)
      end
    end

    UpdateLinkCardAttributionWorker.perform_async(account.id) if candidates.size == PREVIEW_CARD_REATTRIBUTION_LIMIT
  end
end
