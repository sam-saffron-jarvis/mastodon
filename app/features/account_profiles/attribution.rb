# frozen_string_literal: true

module AccountProfiles
  module Attribution
    BATCH_SIZE = 1_000

    module_function

    def permits?(domains, host)
      matches_host?(Array(domains).to_set, host)
    end

    def owner(raw_id)
      id = Account.cast_id(raw_id)
      return unless id

      Account.read { |db| PreviewCardAttributionQueries::Owner.call(db, id:) }
    end

    def refresh_recent(account_id:, domains:)
      candidates = Account.read do |db|
        PreviewCardAttributionQueries::Recent.call(db, account_id:, limit: BATCH_SIZE)
      end
      ids = permitted_ids(candidates, domains)
      unless ids.empty?
        Account.write { |db| PreviewCardAttributionQueries::UpdateAttribution.call(db, account_id:, ids:) }
      end

      UpdateLinkCardAttributionWorker.perform_async(account_id) if candidates.size == BATCH_SIZE
    end

    def batches(account_id, after_id:)
      Enumerator.new do |yielder|
        loop do
          rows = PreviewCard.read { |db| PreviewCardAttributionQueries::Batch.call(db, account_id:, after_id:, limit: BATCH_SIZE) }
          break if rows.empty?

          after_id = rows.last.id
          yielder.yield(rows, after_id)
          break if rows.size < BATCH_SIZE
        end
      end
    end

    def promote_batch(candidates, account_id:, domains:)
      ids = permitted_ids(candidates, domains)
      return if ids.empty?

      PreviewCard.write { |db| PreviewCardAttributionQueries::UpdateAttribution.call(db, account_id:, ids:) }
    end

    def permitted_ids(candidates, domains)
      allowed = Array(domains).to_set
      candidates.filter_map do |candidate|
        candidate.id if matches_host?(allowed, Addressable::URI.parse(candidate.url).normalized_host)
      rescue Addressable::URI::InvalidURIError
        nil
      end
    end
    private_class_method :permitted_ids

    def matches_host?(allowed, host)
      labels = host.to_s.split('.')
      labels.each_index.any? { |index| allowed.include?(labels[index..].join('.')) }
    end
    private_class_method :matches_host?
  end
end
