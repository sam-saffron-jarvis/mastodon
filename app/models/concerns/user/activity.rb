# frozen_string_literal: true

module User::Activity
  extend ActiveSupport::Concern

  # The home and list feeds will be stored for this amount of time, and status
  # fan-out to followers will include only people active within this time frame.
  #
  # Lowering the duration may improve performance if many people sign up, but
  # most will not check their feed every day. Raising the duration reduces the
  # amount of background processing that happens when people become active.
  ACTIVE_DURATION = ENV.fetch('USER_ACTIVE_DAYS', 7).to_i.days

  class_methods do
    def each_recent_sign_in
      return enum_for(__method__) unless block_given?

      each_user_batch(UserQueries::RecentlySignedInBatch, cutoff: ACTIVE_DURATION.ago) do |row|
        user = instantiate(row.user_attributes)
        user.preload_account(Account.instantiate(row.account_attributes))
        yield user
      end
    end

    def each_earlier_sign_in
      return enum_for(__method__) unless block_given?

      each_user_batch(UserQueries::EarlierSignInsBatch, cutoff: ACTIVE_DURATION.ago) { |row| yield instantiate(row.user_attributes) }
    end
  end

  def signed_in_recently?
    current_sign_in_at.present? && current_sign_in_at >= ACTIVE_DURATION.ago
  end

  private

  def inactive_since_duration?
    last_sign_in_at < ACTIVE_DURATION.ago
  end
end
