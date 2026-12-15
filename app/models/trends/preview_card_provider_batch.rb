# frozen_string_literal: true

class Trends::PreviewCardProviderBatch
  include ActiveModel::Model
  include Authorization

  attr_accessor :preview_card_provider_ids, :action, :current_account

  def save
    return unless %w(approve reject).include?(action)

    providers = PreviewCardProvider.find_many(preview_card_provider_ids)
    providers.each { |provider| authorize(provider, :review?) }
    return if providers.empty?

    PreviewCardProvider.write do |db|
      PreviewCardProviderQueries::ReviewMany.call(db, ids: providers.map(&:id), trendable: action == 'approve', reviewed_at: Time.now.utc.floor(6))
    end
  end
end
