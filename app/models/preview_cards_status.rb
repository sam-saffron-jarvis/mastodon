# frozen_string_literal: true

# == Schema Information
#
# Table name: preview_cards_statuses
#
#  url             :string
#  preview_card_id :bigint(8)        not null, primary key
#  status_id       :bigint(8)        not null, primary key
#
class PreviewCardsStatus
  attr_reader :status_id, :preview_card_id, :url

  def self.for_status(status_id)
    row = Status.read { |db| StatusGraphQueries::FindPreviewCardsStatus.call(db, status_id:) }
    new(row.status_id, row.preview_card_id, row.url) if row
  end

  def self.attach!(status:, preview_card:, url: nil)
    url ||= preview_card.original_url || preview_card.url
    Status.write do |db|
      StatusGraphQueries::InsertPreviewCardsStatus.call(db, status_id: status.id, preview_card_id: preview_card.id, url:)
    end
    link = new(status.id, preview_card.id, url, preview_card)
    status.preload_preview_cards_status(link)
    link
  end

  def self.from_payload(link, card)
    return unless link

    new(link.fetch('status_id'), link.fetch('preview_card_id'), link['url'], card && PreviewCard.instantiate(card))
  end

  def initialize(status_id, preview_card_id, url, preview_card = :unloaded)
    @status_id = status_id
    @preview_card_id = preview_card_id
    @url = url
    @preview_card = preview_card unless preview_card.equal?(:unloaded)
  end

  def preview_card
    return @preview_card if defined?(@preview_card)

    @preview_card = PreviewCard.find_by(id: preview_card_id)
  end
end
