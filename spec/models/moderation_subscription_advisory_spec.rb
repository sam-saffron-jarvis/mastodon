# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ModerationSubscriptionAdvisory do
  describe '.for_review_targets' do
    let!(:high_priority) { Fabricate(:moderation_subscription, priority: 0) }
    let!(:low_priority) { Fabricate(:moderation_subscription, priority: 10) }
    let!(:med_priority) { Fabricate(:moderation_subscription, priority: 5) }

    before do
      Fabricate(:moderation_subscription_advisory, target_type: :domain, target_key: 'example.com', moderation_subscription: med_priority)
      Fabricate(:moderation_subscription_advisory, target_type: :domain, target_key: 'example.com', moderation_subscription: low_priority)
      Fabricate(:moderation_subscription_advisory, target_type: :domain, target_key: 'example.com', moderation_subscription: high_priority)
      Fabricate(:moderation_subscription_advisory, target_type: :domain, target_key: 'other.example', moderation_subscription: high_priority)
    end

    it 'returns only the requested domain and loads subscriptions in priority order' do
      expect(described_class.for_review_targets([['domain', 'example.com']]).map(&:moderation_subscription))
        .to eq [high_priority, med_priority, low_priority]
    end
  end
end
