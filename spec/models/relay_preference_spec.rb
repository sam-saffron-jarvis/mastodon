# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RelayPreference do
  it 'requires an actual account and relay before inserting a preference' do
    account = Fabricate(:account)
    relay = Fabricate(:relay)

    expect { described_class.create!(account:) }.to raise_error(Mastodon::Persistence::RecordInvalid)
    expect { described_class.create!(relay:) }.to raise_error(Mastodon::Persistence::RecordInvalid)
  end

  it 'loads the persisted preference for its owner and does not leak it to another account' do
    account = Fabricate(:account)
    relay = Fabricate(:relay)
    preference = described_class.create!(account:, relay:, enabled: true).reload

    expect(preference.account).to eq(account)
    expect(preference.relay.id).to eq(relay.id)
    expect(described_class.for_account(account.id)).to contain_exactly(have_attributes(id: preference.id, enabled: true))
    expect(described_class.for_account(Fabricate(:account).id)).to be_empty
  end
end
