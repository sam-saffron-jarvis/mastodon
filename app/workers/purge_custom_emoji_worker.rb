# frozen_string_literal: true

class PurgeCustomEmojiWorker
  include Sidekiq::IterableJob

  BATCH_SIZE = 1000

  def build_enumerator(domain, cursor:)
    return if domain.blank?

    Enumerator.new do |yielder|
      EmojiPurgeTargets.including_subdomains(domain).each_batch(after_id: cursor.to_i, batch_size: BATCH_SIZE) do |batch|
        yielder.yield(batch, batch.last.id)
      end
    end
  end

  def each_iteration(custom_emojis, _domain)
    custom_emojis.each(&:destroy)
  end
end
