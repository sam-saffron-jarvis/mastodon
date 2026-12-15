# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ModerationSubscriptionAdvisory do
  it 'paginates only the requested subscription by numeric ID', :aggregate_failures do
    owner = Fabricate(:moderation_subscription)
    first = Fabricate(:moderation_subscription_advisory, moderation_subscription: owner)
    foreign = Fabricate(:moderation_subscription_advisory)
    last = Fabricate(:moderation_subscription_advisory, moderation_subscription: owner)
    allow(Kaminari.config).to receive(:default_per_page).and_return(1)

    page = described_class.admin_page_for(owner.id, page: 2)

    expect(page).to contain_exactly(last)
    expect(page.total_count).to eq(2)
    expect(described_class.admin_page_for(owner.id, page: 1)).to contain_exactly(first)
    expect(described_class.admin_page_for(foreign.moderation_subscription_id, page: 1)).to contain_exactly(foreign)
  end

  it 'omits only higher-priority duplicate actions and flags competing actions from other subscriptions' do
    owner = Fabricate(:moderation_subscription, priority: 10)
    preferred = Fabricate(:moderation_subscription, priority: 0)
    equal = Fabricate(:moderation_subscription, priority: 10)
    lower = Fabricate(:moderation_subscription, priority: 20)
    conflicted = Fabricate(:moderation_subscription_advisory, moderation_subscription: owner, target_key: 'conflict.example')
    Fabricate(:moderation_subscription_advisory, moderation_subscription: equal, target_key: conflicted.target_key, action: :accept)
    superseded = Fabricate(:moderation_subscription_advisory, moderation_subscription: owner, target_key: 'superseded.example')
    Fabricate(:moderation_subscription_advisory, moderation_subscription: preferred, target_key: superseded.target_key)
    retained = Fabricate(:moderation_subscription_advisory, moderation_subscription: owner, target_key: 'retained.example')
    Fabricate(:moderation_subscription_advisory, moderation_subscription: lower, target_key: retained.target_key, action: :accept)
    stub_const('ModerationSubscriptionAdvisory::PROCESSING_BATCH_SIZE', 1)

    advisories, conflicts = described_class.for_application(owner.id, %w(reject))

    expect(advisories).to eq([conflicted, retained])
    expect(conflicts).to contain_exactly(conflicted.id)
  end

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
