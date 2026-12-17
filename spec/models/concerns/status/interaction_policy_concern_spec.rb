# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quotes::Approval do
  let(:status) { Fabricate(:status, quote_approval_policy: (0b0101 << 16) | 0b0010) }

  describe '#quote_policy_as_keys' do
    it 'returns the expected values' do
      expect(status.quote_policy_as_keys(:automatic)).to eq ['unsupported_policy', 'followers']
      expect(status.quote_policy_as_keys(:manual)).to eq ['public']
    end
  end

  describe '#quote_policy_for_account' do
    let(:account) { Fabricate(:account) }

    context 'when the account is the author' do
      let(:status) { Fabricate(:status, account: account, quote_approval_policy: 0) }

      it 'returns :automatic' do
        expect(status.quote_policy_for_account(account)).to eq :automatic
      end

      context 'when it is a reblog' do
        let(:status) { Fabricate(:status, account: account, quote_approval_policy: 0, reblog: Fabricate(:status)) }

        it 'returns :denied' do
          expect(status.quote_policy_for_account(account)).to eq :denied
        end
      end
    end

    context 'when the account is not following the user' do
      it 'returns :manual because of the public entry in the manual policy' do
        expect(status.quote_policy_for_account(account)).to eq :manual
      end
    end

    context 'when the account is following the user' do
      before do
        account.follow!(status.account)
      end

      it 'returns :automatic because of the followers entry in the automatic policy' do
        expect(status.quote_policy_for_account(account)).to eq :automatic
      end
    end

    context 'when the account falls into the unknown bucket' do
      let(:status) { Fabricate(:status, quote_approval_policy: (0b0001 << 16) | 0b0100) }

      it 'returns :unknown for an unsupported automatic rule' do
        expect(status.quote_policy_for_account(account)).to eq :unknown
      end
    end
  end

  it 'tests each direction once and prefers a matching automatic rule over public manual access' do
    viewer = Fabricate(:account)
    groups = []
    policy = InteractionPolicy.new((12 << 16) | 2)
    result = described_class.decision(status, viewer.id, policy) { |group| groups << group; group == :following }
    expect(result).to eq(:automatic)
    expect(groups).to eq(%i(followers following))
  end

  it 'does not resample a denied follow direction during manual approval' do
    groups = []
    policy = InteractionPolicy.new((4 << 16) | 12)
    result = described_class.decision(status, Fabricate(:account).id, policy) { |group| groups << group; group == :following }
    expect(result).to eq(:manual)
    expect(groups).to eq(%i(followers following))
  end
end
