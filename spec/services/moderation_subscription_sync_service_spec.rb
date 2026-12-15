# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ModerationSubscriptionSyncService do
  subject { described_class.new }

  def advisory_attributes(subscription)
    ModerationSubscriptionAdvisory.admin_page_for(subscription.id, page: 1).map do |advisory|
      [advisory.target_type, advisory.target_key, advisory.action]
    end
  end

  context 'with a CSV list' do
    let(:moderation_subscription) { Fabricate(:moderation_subscription, type: :csv_list) }

    context 'when the CSV list returns an error' do
      before do
        stub_request(:get, moderation_subscription.url)
          .to_return(status: 500)
      end

      it 'does not update the list' do
        expect { subject.call(moderation_subscription) }
          .to not_change(moderation_subscription, :updated_at)
          .and not_change { advisory_attributes(moderation_subscription) }
      end
    end

    context 'when the CSV list is only domains' do
      let(:raw_csv) do
        <<~CSV
          evil.com
          example.com
        CSV
      end

      before do
        ModerationSubscriptionAdvisory.create!(moderation_subscription_id: moderation_subscription.id, target_type: :domain, target_key: 'benign.com', action: :reject)

        stub_request(:get, moderation_subscription.url)
          .to_return(status: 200, headers: { 'Content-Type': 'text/csv' }, body: raw_csv)
      end

      it 'updates the list accordingly' do
        expect { subject.call(moderation_subscription) }
          .to change(moderation_subscription, :last_synced_at)

        expect(advisory_attributes(moderation_subscription))
          .to contain_exactly(['domain', 'example.com', 'reject'], ['domain', 'evil.com', 'reject'])
      end
    end

    it 'removes obsolete entries for this subscription without affecting another list with the same target' do
      foreign = Fabricate(:moderation_subscription_advisory, target_key: 'obsolete.example')
      owned = Fabricate(:moderation_subscription_advisory, moderation_subscription:, target_key: foreign.target_key)
      stub_request(:get, moderation_subscription.url).to_return(status: 200, body: "current.example\n")

      subject.call(moderation_subscription)

      expect { owned.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(foreign.reload).to be_persisted
      expect(advisory_attributes(moderation_subscription)).to contain_exactly(['domain', 'current.example', 'reject'])
    end

    context 'when the CSV list has a header' do
      let(:raw_csv) do
        <<~CSV
          #domain,#severity
          evil.com,suspend
          suspended.example.com,suspend
          silenced.example.com,silence
          allowed.example.com,allow
        CSV
      end

      before do
        ModerationSubscriptionAdvisory.create!(moderation_subscription_id: moderation_subscription.id, target_type: :domain, target_key: 'benign.com', action: :reject)

        stub_request(:get, moderation_subscription.url)
          .to_return(status: 200, headers: { 'Content-Type': 'text/csv' }, body: raw_csv)
      end

      it 'updates the list accordingly' do
        expect { subject.call(moderation_subscription) }
          .to change(moderation_subscription, :last_synced_at)

        expect(advisory_attributes(moderation_subscription))
          .to contain_exactly(
            ['domain', 'suspended.example.com', 'reject'],
            ['domain', 'silenced.example.com', 'limit'],
            ['domain', 'evil.com', 'reject']
          )
      end
    end
  end

  context 'with a JSON subscription' do
    let(:moderation_subscription) { Fabricate(:moderation_subscription, type: :json) }

    context 'when the JSON list returns an error' do
      before do
        stub_request(:get, moderation_subscription.url)
          .to_return(status: 500)
      end

      it 'does not update the list' do
        expect { subject.call(moderation_subscription) }
          .to not_change(moderation_subscription, :updated_at)
          .and not_change { advisory_attributes(moderation_subscription) }
      end
    end

    context 'when the JSON list exists' do
      let(:raw_json) do
        [
          {
            domain: 'evil.com',
            severity: 'suspend',
            comment: '',
          },
          {
            domain: 'suspended.example.com',
            severity: 'suspend',
            comment: '',
          },
          {
            domain: 'silenced.example.com',
            severity: 'silence',
            comment: '',
          },
          {
            domain: 'allowed.example.com',
            severity: 'allow',
            comment: '',
          },
        ].to_json
      end

      before do
        ModerationSubscriptionAdvisory.create!(moderation_subscription_id: moderation_subscription.id, target_type: :domain, target_key: 'benign.com', action: :reject)

        stub_request(:get, moderation_subscription.url)
          .to_return(status: 200, headers: { 'Content-Type': 'application/json' }, body: raw_json)
      end

      it 'updates the list accordingly' do
        expect { subject.call(moderation_subscription) }
          .to change(moderation_subscription, :last_synced_at)

        expect(advisory_attributes(moderation_subscription))
          .to contain_exactly(
            ['domain', 'suspended.example.com', 'reject'],
            ['domain', 'silenced.example.com', 'limit'],
            ['domain', 'evil.com', 'reject']
          )
      end
    end
  end
end
