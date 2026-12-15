# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CustomEmoji, :attachment_processing do
  describe 'admin shortcode search' do
    subject { CustomEmojiFilter.new(shortcode: search_term).page(1) }

    let!(:custom_emoji) { Fabricate(:custom_emoji, shortcode: shortcode) }

    context 'when shortcode is exact' do
      let(:shortcode) { 'blobpats' }
      let(:search_term) { 'blobpats' }

      it 'finds emoji' do
        expect(subject).to include(custom_emoji)
      end
    end

    context 'when shortcode is partial' do
      let(:shortcode) { 'blobpats' }
      let(:search_term) { 'blob' }

      it 'finds emoji' do
        expect(subject).to include(custom_emoji)
      end
    end
  end

  describe '#local?' do
    subject { custom_emoji.local? }

    let(:custom_emoji) { Fabricate(:custom_emoji, domain: domain) }

    context 'when domain is nil' do
      let(:domain) { nil }

      it 'returns true' do
        expect(subject).to be true
      end
    end

    context 'when domain is present' do
      let(:domain) { 'example.com' }

      it 'returns false' do
        expect(subject).to be false
      end
    end
  end

  describe '#object_type' do
    it 'returns :emoji' do
      custom_emoji = Fabricate(:custom_emoji)
      expect(custom_emoji.object_type).to be :emoji
    end
  end

  describe '.from_text' do
    subject { described_class.from_text(text, nil) }

    let!(:emojo) { Fabricate(:custom_emoji, shortcode: 'coolcat') }

    context 'with plain text' do
      let(:text) { 'Hello :coolcat:' }

      it 'returns records used via shortcodes in text' do
        expect(subject).to include(emojo)
      end
    end

    context 'with html' do
      let(:text) { '<p>Hello :coolcat:</p>' }

      it 'returns records used via shortcodes in text' do
        expect(subject).to include(emojo)
      end
    end
  end

  describe 'Normalizations' do
    describe 'domain' do
      it { is_expected.to normalize(:domain).from('  www.mastodon.host   ').to('www.mastodon.host') }
      it { is_expected.to normalize(:domain).from('wWw.MaStOdOn.CoM').to('www.mastodon.com') }
      it { is_expected.to normalize(:domain).from(nil).to(nil) }
    end
  end

  describe 'Validations' do
    subject { Fabricate.build :custom_emoji }

    it 'rejects a duplicate shortcode within its domain, including local emoji, but accepts the row itself' do
      local = Fabricate(:custom_emoji, shortcode: 'wave')
      remote = Fabricate(:custom_emoji, shortcode: 'wave', domain: 'remote.example')
      expect(local.reload).to be_valid
      expect(remote.reload).to be_valid

      [nil, ' REMOTE.Example '].each do |domain|
        duplicate = Fabricate.build(:custom_emoji, shortcode: 'wave', domain:)
        expect(duplicate).not_to be_valid
        expect(duplicate.errors.of_kind?(:shortcode, :taken)).to be(true)
      end
      expect(described_class.by_shortcode('wave')).to eq(local)
      expect(described_class.by_shortcode('wave', domain: remote.domain)).to eq(remote)
    end

    it 'folds case only on local import, not when resolving a reaction' do
      local = Fabricate(:custom_emoji, shortcode: 'Wave', disabled: true)
      Fabricate(:custom_emoji, shortcode: 'wave', domain: 'remote.example')
      expect(described_class.import_match('wave')).to eq(local)
      expect(described_class.for_reaction('Wave')).to be_nil
      local.update!(disabled: false)
      expect(described_class.for_reaction('wave')).to be_nil
      expect(described_class.for_reaction('Wave')).to eq(local)
    end

    it { is_expected.to validate_length_of(:shortcode).is_at_least(described_class::MINIMUM_SHORTCODE_SIZE).is_at_most(described_class::MAX_SHORTCODE_SIZE) }
    it { is_expected.to allow_values('cats').for(:shortcode) }
    it { is_expected.to_not allow_values('@#$@#$', 'X').for(:shortcode) }

    context 'when remote' do
      subject { Fabricate.build :custom_emoji, domain: 'host.example' }

      it { is_expected.to validate_length_of(:shortcode).is_at_most(described_class::MAX_FEDERATED_SHORTCODE_SIZE) }
    end
  end
end
