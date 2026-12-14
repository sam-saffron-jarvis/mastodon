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
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)

  attribute :preview_card_id, I
  attribute :status_id, I
  attribute :url, ActiveModel::Type::String.new

  def status=(record)
    @status = record
    self.status_id = record&.id
  end

  def preview_card=(record)
    @preview_card = record
    self.preview_card_id = record&.id
  end

  def id
    [preview_card_id, status_id]
  end

  def preview_card
    return @preview_card if defined?(@preview_card)

    @preview_card = preview_card_id && PreviewCard.find_by(id: preview_card_id)
  end

  def preload_preview_card(record)
    @preview_card = record
    self
  end

  def status
    return @status if defined?(@status)

    @status = status_id && Status.find_by(id: status_id)
  end

  def preload_status(record)
    @status = record
    self
  end

  class << self
    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:status_id]
        row = read { |db| StatusGraphQueries::FindPreviewCardsStatus.call(db, status_id: attrs[:status_id]) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      super
    end

    def create(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save!
      record
    end

    def where(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:status_id]
        row = read { |db| StatusGraphQueries::FindPreviewCardsStatus.call(db, status_id: attrs[:status_id]) }
        return row ? [instantiate(row.to_h.stringify_keys)] : []
      end
      raise ArgumentError, "Unsupported PreviewCardsStatus condition: #{attributes.inspect}"
    end
  end

  def save(**options)
    binds = { preview_card_id: preview_card&.id || preview_card_id, status_id: status_id,
              url: url || preview_card&.original_url || preview_card&.url }
    self.class.write { |db| StatusGraphQueries::InsertPreviewCardsStatus.call(db, **binds) }
    @status&.preload_preview_cards_status(self) if @status.respond_to?(:preload_preview_cards_status)
    mark_persisted
    true
  end

  def save!(**)
    save(**)
    true
  end

  def delete
    self.class.write { |db| StatusGraphQueries::DeletePreviewCardsStatus.call(db, status_id: status_id) }
  end
end
