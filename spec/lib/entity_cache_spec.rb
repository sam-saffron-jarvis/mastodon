# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EntityCache do
  let(:local_account)  { Fabricate(:account, domain: nil, username: 'alice') }
  let(:remote_account) { Fabricate(:account, domain: 'remote.test', username: 'bob', url: 'https://remote.test/') }

  describe '#mention' do
    it 'finds projected local and remote accounts case-insensitively', :aggregate_failures do
      local_account
      remote_account

      expect(described_class.instance.mention('ALICE', nil)).to eq(local_account)
      expect(described_class.instance.mention('BOB', 'REMOTE.TEST')).to eq(remote_account)
      expect(described_class.instance.mention('BOB', 'handle.invalid')).to be_nil
    end
  end

  describe '#emoji' do
    subject { described_class.instance.emoji(shortcodes, domain) }

    context 'when the cache contains no emoji' do
      let(:shortcodes) { %w(second first hidden missing) }
      let(:domain) { nil }

      it 'returns enabled emoji in shortcode order' do
        first = Fabricate(:custom_emoji, shortcode: 'first')
        second = Fabricate(:custom_emoji, shortcode: 'second')
        Fabricate(:custom_emoji, shortcode: 'hidden', disabled: true)
        Fabricate(:custom_emoji, shortcode: 'missing', domain: 'remote.test')

        expect(subject).to eq([second, first])
      end
    end

    context 'when called with an empty list of shortcodes' do
      let(:shortcodes) { [] }
      let(:domain)     { 'example.org' }

      it 'returns an empty array' do
        expect(subject).to eq []
      end
    end
  end
end
