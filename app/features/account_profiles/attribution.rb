# frozen_string_literal: true

module AccountProfiles
  module Attribution
    BATCH_SIZE = 1_000

    module_function

    def permits?(domains, host)
      segments = host.to_s.split('.')
      suffixes = Array.new(segments.size) { |index| segments[index..].join('.') }
      domains.to_set.intersect?(suffixes.to_set)
    end

    def refresh_recent(account_id:, domains:)
      candidates = Account.read do |db|
        PreviewCardAttributionQueries::Recent.call(db, account_id:, limit: BATCH_SIZE)
      end
      ids = permitted_ids(candidates, domains)
      unless ids.empty?
        Account.write { |db| update(db, account_id:, author_account_id: account_id, ids:) }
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

    def promote_batch(candidates, account_id:, author_account_id:, domains:)
      ids = permitted_ids(candidates, domains)
      return if ids.empty?

      PreviewCard.write { |db| update(db, account_id:, author_account_id:, ids:) }
    end

    def permitted_ids(candidates, domains)
      candidates.filter_map do |candidate|
        candidate.id if permits?(domains, Addressable::URI.parse(candidate.url).normalized_host)
      rescue Addressable::URI::InvalidURIError
        nil
      end
    end
    private_class_method :permitted_ids

    def update(db, account_id:, author_account_id:, ids:)
      # Another worker can reassign the card after this batch was read.
      PreviewCardAttributionQueries::UpdateAttribution.call(db, account_id:, author_account_id:, ids:)
    end
    private_class_method :update
  end
end
