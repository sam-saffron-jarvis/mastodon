# frozen_string_literal: true

class AccountSuggestions
  include DatabaseHelper

  SOURCES = [
    AccountSuggestions::SettingSource,
    AccountSuggestions::FriendsOfFriendsSource,
    AccountSuggestions::SimilarProfilesSource,
    AccountSuggestions::GlobalSource,
    AccountSuggestions::FaspSource,
  ].freeze

  BATCH_SIZE = 40

  def initialize(account)
    @account = account
  end

  def get(limit, offset = 0)
    with_read_replica do
      account_ids_with_sources = Rails.cache.fetch("follow_recommendations/#{@account.id}", expires_in: 15.minutes) do
        rows = SOURCES.flat_map { |klass| klass.new.get(@account, limit: BATCH_SIZE) }
        rows.each_with_object({}) do |(account_id, source), h|
          (h[account_id] ||= []).concat(Array(source).map(&:to_sym))
        end.to_a.shuffle
      end

      # The sources deliver accounts that haven't yet been followed, are not blocked,
      # and so on. Since we reset the cache on follows, blocks, and so on, we don't need
      # a complicated query on this end.

      account_ids = account_ids_with_sources[offset, limit] || []
      return [] if account_ids.empty?

      ids = account_ids.map(&:first).filter_map { |id| Account.cast_id(id) }
      rows = Account.read { |db| Queries::Profiles.call(db, ids:) }
      accounts_map = rows.transform_values do |row|
        Account.instantiate(row.account_attributes).tap do |account|
          account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
          account.preload_user(User.instantiate(row.user_attributes))
        end
      end

      account_ids.filter_map do |(account_id, sources)|
        next unless accounts_map.key?(account_id)

        AccountSuggestions::Suggestion.new(
          account: accounts_map[account_id],
          sources: sources
        )
      end
    end
  end

  def remove(target_account_id)
    FollowRecommendationMutes.dismiss(account_id: @account.id, target_account_id: target_account_id)
  end
end
