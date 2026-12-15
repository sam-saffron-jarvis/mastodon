# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EmailDistributionWorker do
  let(:worker) { described_class.new }

  describe '#perform' do
    subject { worker.perform(account_id) }

    let(:account_id) { nil }

    context 'when email subscription setting is true but configuration is false' do
      around do |example|
        original = Rails.application.config.x.email_subscriptions
        Rails.application.config.x.email_subscriptions = false
        Setting.email_subscriptions = true
        example.run
        Rails.application.config.x.email_subscriptions = original
      end

      it { is_expected.to be_nil }
    end

    context 'when email subscription setting is false and configuration is true' do
      around do |example|
        original = Rails.application.config.x.email_subscriptions
        Rails.application.config.x.email_subscriptions = true
        Setting.email_subscriptions = false
        example.run
        Rails.application.config.x.email_subscriptions = original
      end

      it { is_expected.to be_nil }
    end

    context 'when email subscription setting and configuration are enabled' do
      around do |example|
        original = Rails.application.config.x.email_subscriptions
        Rails.application.config.x.email_subscriptions = true
        Setting.email_subscriptions = true
        example.run
        Rails.application.config.x.email_subscriptions = original
      end

      context 'when account is invalid' do
        let(:account_id) { 123_123_123 }

        it { is_expected.to be_nil }
      end

      context 'when user has subscriptions disabled' do
        let(:account_id) { account.id }
        let(:account) { Fabricate(:user, settings_attributes: { 'email_subscriptions' => false }).account }

        it { is_expected.to be_nil }
      end

      context 'when user has subscriptions enabled' do
        let(:account_id) { account.id }
        let(:account) { Fabricate(:user, role:, settings_attributes: { 'email_subscriptions' => true }).account }
        let(:role) { Fabricate(:user_role, permissions: UserRole::FLAGS[:manage_email_subscriptions]) }

        context 'when user does not have subscriptions' do
          it { is_expected.to be_nil }
        end

        context 'when user has subscriptions' do
          let!(:email_subscription) { Fabricate :email_subscription, confirmed_at: 2.days.ago, account: }

          context 'when user does not have statuses' do
            it { is_expected.to be_nil }
          end

          context 'when user has statuses', :inline_jobs do
            let(:status) { Fabricate :status, account: }

            before do
              # Simulate PostStatusService marking for delivery
              redis.sadd("email_subscriptions:#{account_id}:next_batch", status.id)
            end

            it 'sends the public post to the confirmed recipient and drains the batch', :aggregate_failures do
              expect { subject }.to send_email(to: email_subscription.email)
              expect(redis.smembers("email_subscriptions:#{account_id}:next_batch")).to be_empty
            end

            it 'includes public self replies but excludes replies to others, boosts, private, missing, and foreign posts', :aggregate_failures do
              self_reply = Fabricate(:status, account:, thread: status, text: 'Public self reply')
              other_status = Fabricate(:status, text: 'Foreign author')
              reply = Fabricate(:status, account:, thread: other_status, text: 'Reply to another account')
              boost = Fabricate(:status, account:, reblog: other_status)
              private_status = Fabricate(:status, account:, visibility: :private, text: 'Private content')
              redis.sadd("email_subscriptions:#{account_id}:next_batch", [self_reply, other_status, reply, boost, private_status].map(&:id) + [2**63 - 1])
              unconfirmed = Fabricate(:email_subscription, account:)

              deliveries = capture_emails { subject }

              expect(deliveries.map(&:to)).to eq([[email_subscription.email]])
              expect(deliveries.first.text_part.decoded).to include('Public self reply', status.text)
              expect(deliveries.first.text_part.decoded).not_to include('Foreign author', 'Reply to another account', 'Private content', unconfirmed.email)
              expect(redis.smembers("email_subscriptions:#{account_id}:next_batch")).to be_empty
            end
          end
        end
      end
    end
  end
end
