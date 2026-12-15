# frozen_string_literal: true

class Vacuum::PreviewCardsVacuum
  def initialize(retention_period)
    @retention_period = retention_period
  end

  def perform
    vacuum_cached_images! if retention_period?
  end

  private

  def vacuum_cached_images!
    PreviewCard.cached_image_batches(before: @retention_period.ago).each do |cards|
      AttachmentBatch.new(PreviewCard, cards).clear
    rescue => e
      Rails.logger.error("Skipping batch while removing cached preview cards due to error: #{e}")
    end
  end

  def retention_period?
    @retention_period.present?
  end
end
