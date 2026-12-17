# frozen_string_literal: true

class FollowRecommendationFilter
  KEYS = %i(
    language
    status
  ).freeze

  attr_reader :params, :language

  def initialize(params)
    @language = usable_language(params.delete('language') || I18n.locale)
    @params   = params
  end

  def page(number)
    limit = Account.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit
    rows, total = Account.read do |db|
      if params['status'] == 'suppressed'
        [FollowRecommendationQueries::AdminSuppressed.call(db, limit:, offset:), FollowRecommendationQueries::AdminSuppressedCount.call(db)]
      else
        [FollowRecommendationQueries::AdminCandidates.call(db, locale: language, limit:, offset:), FollowRecommendationQueries::AdminCandidateCount.call(db)]
      end
    end

    accounts = rows.map do |row|
      Account.instantiate(row.account_attributes).tap do |account|
        account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
      end
    end
    Kaminari.paginate_array(accounts, total_count: total, limit:, offset:)
  end

  private

  def usable_language(locale)
    return locale if Trends.available_locales.include?(locale)

    locale = locale.to_s.split(/[_-]/).first
    return locale if Trends.available_locales.include?(locale)

    nil
  end
end
