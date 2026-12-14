# frozen_string_literal: true

class UpdateLinkCardAttributionWorker
  include Sidekiq::IterableJob

  BATCH_SIZE = 1000

  def build_enumerator(account_id, cursor:)
    @account = Account.find_by(id: account_id)
    return if @account.blank?

    Enumerator.new do |yielder|
      after_id = cursor.to_i
      loop do
        rows = PreviewCard.read do |db|
          PreviewCardAttributionQueries::Batch.call(db, account_id: @account.id, after_id: after_id, limit: BATCH_SIZE)
        end
        break if rows.empty?

        batch = rows.map { |row| PreviewCard.instantiate(row.to_h.stringify_keys) }
        yielder.yield(batch, batch.last.id)
        break if batch.size < BATCH_SIZE

        after_id = batch.last.id
      end
    end
  end

  def each_iteration(preview_cards, account_id)
    attributable_cards = preview_cards.select do |preview_card|
      @account.can_be_attributed_from?(preview_card.domain)
    rescue Addressable::URI::InvalidURIError
      false
    end
    return if attributable_cards.empty?

    PreviewCard.write do |db|
      PreviewCardAttributionQueries::UpdateAttribution.call(
        db,
        account_id: @account.id,
        author_account_id: account_id,
        ids: attributable_cards.map(&:id)
      )
    end
  end
end
