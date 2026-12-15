# frozen_string_literal: true

module InstanceTerms::Distribution
  BATCH_SIZE = 1_000

  def self.enqueue!(id)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, tx|
      claimed = InstanceTerms::Queries::ClaimDistribution.call(db, id:, now: Time.now.utc)
      raise Mastodon::Persistence::RecordNotFound unless claimed

      tx.after_commit { Admin::DistributeTermsOfServiceNotificationWorker.perform_async(id) }
    end
  end

  def self.recipient_count(terms)
    return 0 unless terms.published?

    TermsOfService.read do |db|
      InstanceTerms::Queries::RecipientCount.call(db, published_at: terms.published_at, cutoff: terms.email_notification_cutoff)
    end
  end

  # The resume cursor is the last user ID yielded, not a position in the
  # list. Activity and suspension can change between Sidekiq iterations.
  def self.batches(terms, cursor:)
    Enumerator.new do |out|
      next unless terms.published?

      after_id = cursor.to_i
      loop do
        ids = TermsOfService.read do |db|
          InstanceTerms::Queries::RecipientBatch.call(db, published_at: terms.published_at, cutoff: terms.email_notification_cutoff, after_id:, limit: BATCH_SIZE)
        end
        break if ids.empty?

        after_id = ids.last
        out.yield(ids, after_id)
        break if ids.size < BATCH_SIZE
      end
    end
  end
end
