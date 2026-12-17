# frozen_string_literal: true

class ReblogService < BaseService
  include Authorization

  # Reblog a status and notify its local author and remote followers.
  # @param [Account] account Account to reblog from
  # @param [Status] requested_status Status to be reblogged
  # @param [Hash] options
  # @option [String] :visibility
  # @option [Boolean] :with_rate_limit
  # @return [Status]
  def call(account, requested_status, options = {})
    original = requested_status.proper || raise(Mastodon::Persistence::RecordNotFound)
    authorize_with account, original, :reblog?

    rate_limit = ActiveModel::Type::Boolean.new.cast(options[:with_rate_limit])
    Reblogs::Persistence.find_or_create(account, original, after_commit: method(:distribute), rate_limit:) do
      visibility = if original.hidden?
                     original.visibility
                   else
                     options[:visibility] || account.user&.setting_default_privacy
                   end
      { text: '', visibility: }
    end
  end

  private

  def distribute(boost)
    Trends.register!(boost)
    DistributionWorker.perform_async(boost.id)
    ActivityPub::DistributionWorker.perform_async(boost.id)

    original = boost.reblog
    LocalNotificationWorker.perform_async(original.account_id, boost.id, 'Status', 'reblog') if original.account.local?
    ActivityTracker.increment('activity:interactions')
  end
end
