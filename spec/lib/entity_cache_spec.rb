# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EntityCache do
  let(:local_account)  { Fabricate(:account, domain: nil, username: 'alice') }
  let(:remote_account) { Fabricate(:account, domain: 'remote.test', username: 'bob', url: 'https://remote.test/') }

  describe '#mention' do
    it 'finds projected local and remote accounts case-insensitively', :aggregate_failures do
      local_account
      remote_account
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      expect(EntityCacheQueries::Mention.variant(:local)).to receive(:call).once.and_call_original
      expect(described_class.instance.mention('alice', nil)).to eq(local_account)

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

    it 'uses the Home source only on a miss and preserves the mixed-cache snapshot', :aggregate_failures do
      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(cache)
      remote_domain = 'remote.test'
      cache_lookup = described_class.instance
      stale = Fabricate(:custom_emoji, domain: remote_domain, visible_in_picker: true)
      fresh = Fabricate(:custom_emoji, domain: remote_domain)
      local = Fabricate(:custom_emoji)
      expect(cache_lookup.emoji([stale.shortcode], remote_domain)).to eq([stale])
      # Simulate an external edit without the normal invalidation callback.
      ApplicationRecord.with_connection do |connection|
        connection.raw_connection.exec_params('UPDATE custom_emojis SET visible_in_picker = FALSE WHERE id = $1', [stale.id])
      end
      expect(HomeStatusRenderReads).to receive(:with).with(connection_owner: CustomEmoji).once.and_call_original

      mixed = cache_lookup.emoji([stale.shortcode, local.shortcode, fresh.shortcode], remote_domain, source: HomeStatusRenderReads)
      warm = cache_lookup.emoji([fresh.shortcode, stale.shortcode], remote_domain, source: HomeStatusRenderReads)

      expect(mixed).to eq([stale, fresh])
      expect(mixed.first.visible_in_picker).to be true
      expect(warm).to eq([fresh, stale])
      expect(warm.last.visible_in_picker).to be false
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
