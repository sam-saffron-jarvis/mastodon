# frozen_string_literal: true

class AccountSuggestions::FaspSource < AccountSuggestions::Source
  def get(account, limit: DEFAULT_LIMIT)
    return [] unless Mastodon::Feature.fasp_enabled?

    account_ids = fasp_follow_recommendations_for(account)
    return [] if account_ids.empty?

    eligible_ids(account, ids: account_ids, limit: limit).map do |account_id|
      [account_id, :fasp]
    end
  end

  private

  def fasp_follow_recommendations_for(account)
    Fasp::FollowRecommendation.recommended_account_ids(account.id)
  end
end
