# frozen_string_literal: true

class PurgeCustomEmojiWorker
  include Sidekiq::IterableJob

  BATCH_SIZE = 1000

  def build_enumerator(domain, cursor:)
    return if domain.blank?

    Enumerator.new do |yielder|
      scoped = CustomEmoji.by_domain_and_subdomains(domain).to_a.sort_by(&:id)
      after_id = cursor.to_i
      loop do
        batch = scoped.select { |emoji| emoji.id > after_id }.first(BATCH_SIZE)
        break if batch.empty?

        yielder.yield(batch, batch.last.id)
        break if batch.size < BATCH_SIZE

        after_id = batch.last.id
      end
    end
  end

  def each_iteration(custom_emojis, _domain)
    custom_emojis.each(&:destroy)
  end
end
