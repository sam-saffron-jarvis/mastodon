# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ModerationSubscription do
  it 'reads synchronization and priority orders explicitly, with stable ties', :aggregate_failures do
    low = Fabricate(:moderation_subscription, priority: 9)
    high = Fabricate(:moderation_subscription, priority: -1)
    tied = Fabricate(:moderation_subscription, priority: -1)

    expect(described_class.for_admin_index).to eq([high, tied, low])
    expect(described_class.for_application).to eq([low, tied, high])
    expect(described_class.for_synchronization).to eq([low, high, tied])
  end

  it 'looks up only the requested configured list by ID', :aggregate_failures do
    subscription = Fabricate(:moderation_subscription)
    Fabricate(:moderation_subscription)

    expect(described_class.find_by(id: subscription.id)).to eq(subscription)
    expect(described_class.find_by(id: 2**63)).to be_nil
    expect { described_class.find(2**63) }.to raise_error(Mastodon::Persistence::RecordNotFound)
  end
end
