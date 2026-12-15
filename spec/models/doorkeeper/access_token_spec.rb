# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Doorkeeper::AccessToken do
  describe '#web_push_subscriptions' do
    it 'reads and removes only the subscriptions for this token', :aggregate_failures do
      user = Fabricate(:user)
      token = Fabricate(:access_token, resource_owner_id: user.id)
      own = Fabricate(:web_push_subscription, user:, access_token: token)
      other = Fabricate(:web_push_subscription, user:)

      loaded = token.web_push_subscriptions.sole
      expect(loaded.id).to eq(own.id)
      expect(loaded.access_token).to eq(token)
      Web::PushSubscription.delete_for_tokens([token.id])
      expect(token.web_push_subscriptions).to be_empty
      expect(other.reload.user_id).to eq(user.id)
    end
  end

  describe 'Validations' do
    subject { Fabricate :access_token }

    it { is_expected.to validate_presence_of(:token) }
  end

  describe 'Scopes' do
    describe '.expired' do
      let!(:unexpired) { Fabricate :access_token, expires_in: 10.hours }
      let!(:expired) do
        travel_to 10.minutes.ago do
          Fabricate :access_token, expires_in: 5.minutes
        end
      end

      it 'returns records past their expired time' do
        expect(described_class.expired)
          .to include(expired)
          .and not_include(unexpired)
      end
    end

    describe '.revoked' do
      let!(:revoked) { Fabricate :access_token, revoked_at: 10.minutes.ago }
      let!(:unrevoked) { Fabricate :access_token, revoked_at: 10.minutes.from_now }

      it 'returns records past their expired time' do
        expect(described_class.revoked)
          .to include(revoked)
          .and not_include(unrevoked)
      end
    end
  end

  describe '#revoke' do
    let(:record) { Fabricate :access_token, revoked_at: 10.days.from_now }

    it 'marks the record as revoked' do
      expect { record.revoke }
        .to change(record, :revoked_at).to(be_within(1).of(Time.now.utc))
    end
  end

  describe '#update_last_used' do
    let(:record) { Fabricate :access_token, last_used_at: nil, last_used_ip: nil }
    let(:request) { instance_double(ActionDispatch::Request, remote_ip: '1.1.1.1') }

    it 'records the request time and address' do
      expect { record.update_last_used(request) }
        .to change(record, :last_used_at).to(be_within(1).of(Time.now.utc))
        .and change(record, :last_used_ip).to(IPAddr.new('1.1.1.1'))
    end
  end
end
