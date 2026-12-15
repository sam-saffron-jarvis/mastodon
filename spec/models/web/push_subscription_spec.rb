# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Web::PushSubscription do
  subject { described_class.new(data: data) }

  let(:account) { Fabricate(:account) }

  let(:policy) { 'all' }

  let(:data) do
    {
      policy: policy,

      alerts: {
        mention: true,
        reblog: false,
        follow: true,
        follow_request: false,
        favourite: true,
      },
    }
  end

  describe '.unsubscribe_for' do
    let(:user) { Fabricate(:user) }
    let(:application) { Fabricate(:application) }

    def subscribe(owner, app, revoked_at: nil)
      token = Fabricate(:access_token, resource_owner_id: owner.id, application: app, revoked_at:)
      Fabricate(:web_push_subscription, user: owner, access_token: token)
    end

    it 'leaves all other subscriptions alone when the owner has no tokens for this application' do
      other_user = subscribe(Fabricate(:user), application)
      other_app = subscribe(user, Fabricate(:application))

      described_class.unsubscribe_for(application.id, user)

      expect(other_user.reload).to be_persisted
      expect(other_app.reload).to be_persisted
    end

    it 'removes every matching live subscription, but not revoked or unrelated rows', :aggregate_failures do
      removed = Array.new(2) { subscribe(user, application) }
      revoked = subscribe(user, application, revoked_at: 1.day.ago)
      other = subscribe(Fabricate(:user), application)

      2.times { described_class.unsubscribe_for(application.id.to_s, user) }

      removed.each { |subscription| expect { subscription.reload }.to raise_error(Mastodon::Persistence::RecordNotFound) }
      expect(revoked.reload).to be_persisted
      expect(other.reload).to be_persisted
    end
  end

  describe '#pushable?' do
    let(:notification_type) { :mention }
    let(:notification) { Fabricate(:notification, account: account, type: notification_type) }

    %i(mention reblog follow follow_request favourite).each do |type|
      context "when notification is a #{type}" do
        let(:notification_type) { type }

        it 'returns boolean corresponding to alert setting' do
          expect(subject.pushable?(notification)).to eq data[:alerts][type]
        end
      end
    end

    context 'when policy is all' do
      let(:policy) { 'all' }

      it 'returns true' do
        expect(subject.pushable?(notification)).to be true
      end
    end

    context 'when policy is none' do
      let(:policy) { 'none' }

      it 'returns false' do
        expect(subject.pushable?(notification)).to be false
      end
    end

    context 'when policy is followed' do
      let(:policy) { 'followed' }

      context 'when notification is from someone you follow' do
        before do
          account.follow!(notification.from_account)
        end

        it 'returns true' do
          expect(subject.pushable?(notification)).to be true
        end
      end

      context 'when notification is not from someone you follow' do
        it 'returns false' do
          expect(subject.pushable?(notification)).to be false
        end
      end
    end

    context 'when policy is follower' do
      let(:policy) { 'follower' }

      context 'when notification is from someone who follows you' do
        before do
          notification.from_account.follow!(account)
        end

        it 'returns true' do
          expect(subject.pushable?(notification)).to be true
        end
      end

      context 'when notification is not from someone who follows you' do
        it 'returns false' do
          expect(subject.pushable?(notification)).to be false
        end
      end
    end
  end

  describe 'Delegations' do
    it { is_expected.to delegate_method(:token).to(:access_token).with_prefix(:associated_access) }
  end
end
