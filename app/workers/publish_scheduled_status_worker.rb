# frozen_string_literal: true

class PublishScheduledStatusWorker
  include Sidekiq::Worker

  sidekiq_options lock: :until_executed, lock_ttl: 1.hour.to_i

  def perform(scheduled_status_id)
    scheduled_status = NativeScheduledStatus.take_for_publication!(scheduled_status_id)

    account = Account.find(scheduled_status.account_id)

    return true if account.user_disabled?

    options = options_with_objects(scheduled_status.params.with_indifferent_access)
    return true if options[:thread] && !StatusPolicy.new(account, options[:thread]).show?
    return true if options[:quoted_status] && !StatusPolicy.new(account, options[:quoted_status]).quote?

    PostStatusService.new.call(account, options)
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::Persistence::RecordInvalid
    true
  end

  def options_with_objects(options)
    options.tap do |options_hash|
      options_hash[:application] = Doorkeeper::Application.find(options_hash.delete(:application_id)) if options[:application_id]
      options_hash[:thread]      = Status.find(options_hash.delete(:in_reply_to_id)) if options_hash[:in_reply_to_id]
      options_hash[:quoted_status] = Status.find(options_hash.delete(:quoted_status_id)) if options_hash[:quoted_status_id]
    end
  end
end
