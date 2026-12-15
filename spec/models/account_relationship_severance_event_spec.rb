# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountRelationshipSeveranceEvent do
  describe '.fetch_for_account!' do
    it 'loads the owner and event, and rejects another account’s lookup' do
      account = Fabricate(:account)
      event = Fabricate(:relationship_severance_event)
      record = described_class.record_for_account!(account_id: account.id, relationship_severance_event_id: event.id)

      result = described_class.fetch_for_account!(account.id, record.id)
      expect(result.account).to eq(account)
      expect(result.relationship_severance_event.id).to eq(event.id)
      expect { described_class.fetch_for_account!(Fabricate(:account).id, record.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
    end
  end

  describe '#identifier' do
    subject { account_relationship_severance_event.identifier }

    let(:account_relationship_severance_event) { Fabricate.build :account_relationship_severance_event, relationship_severance_event:, created_at: DateTime.new(2026, 3, 15, 1, 2, 3) }
    let(:relationship_severance_event) { Fabricate.build :relationship_severance_event, target_name: 'host.example' }

    context 'with a hostname target and timestamp' do
      it { is_expected.to eq('host.example-2026-03-15') }
    end
  end

  describe '.record_for_account!' do
    it 'snapshots both directions for the specific account and event' do
      account = Fabricate(:account)
      event = Fabricate(:relationship_severance_event)
      remote = Fabricate(:account, domain: 'remote.example')
      active = Fabricate(:severed_relationship, relationship_severance_event: event, local_account: account, remote_account: remote, direction: :active, show_reblogs: false, notify: true, languages: ['en'])
      Fabricate(:severed_relationship, relationship_severance_event: event, local_account: account, direction: :active)
      Fabricate(:severed_relationship, relationship_severance_event: event, local_account: account, direction: :passive)
      Fabricate(:severed_relationship, relationship_severance_event: event, direction: :passive)
      Fabricate(:severed_relationship, local_account: account, direction: :passive)

      record = described_class.record_for_account!(account_id: account.id, relationship_severance_event_id: event.id)

      result = described_class.fetch_for_account!(account.id, record.id)
      expect(result).to have_attributes(following_count: 2, followers_count: 1)
      expect(result.following_export_rows).to include(have_attributes(username: remote.username, domain: remote.domain, show_reblogs: active.show_reblogs, notify: active.notify, languages: ['en']))
      expect(result.following_export_rows.size).to eq(2)
      expect(result.followers_export_rows.size).to eq(1)
    end
  end
end
