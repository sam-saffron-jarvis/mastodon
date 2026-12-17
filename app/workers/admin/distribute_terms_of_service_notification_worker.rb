# frozen_string_literal: true

class Admin::DistributeTermsOfServiceNotificationWorker
  include Sidekiq::IterableJob
  include BulkMailingConcern

  def build_enumerator(terms_of_service_id, cursor:)
    @terms_of_service = TermsOfService.find(terms_of_service_id)

    InstanceTerms::Distribution.batches(@terms_of_service, cursor:)
  rescue Mastodon::Persistence::RecordNotFound
    nil
  end

  def each_iteration(batch_of_users, _terms_of_service_id)
    push_bulk_mailer(UserMailer, :terms_of_service_changed, batch_of_users.map { |id| [id, @terms_of_service.id] })
  end

  def on_start
    @terms_of_service.require_interstitial!
  end
end
