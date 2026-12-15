# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CustomEmojiFilter do
  describe '#page' do
    subject { described_class.new(params).page(1) }

    let!(:custom_emoji_domain_a) { Fabricate(:custom_emoji, domain: 'a') }
    let!(:custom_emoji_domain_b) { Fabricate(:custom_emoji, domain: 'b') }
    let!(:custom_emoji_domain_nil) { Fabricate(:custom_emoji, domain: nil, shortcode: 'hoge') }

    it 'keeps remote domain and shortcode filters when counting later pages' do
      query = described_class.new(remote: true, shortcode: 'code_', page: 2)

      items = query.page(2, limit: 1)

      expect(items).to contain_exactly(custom_emoji_domain_b)
      expect(items.total_count).to eq(2)
    end

    context 'when params have values' do
      context 'when local' do
        let(:params) { { local: true, by_domain: 'a' } }

        it 'returns local emoji and ignores the domain' do
          expect(subject).to contain_exactly(custom_emoji_domain_nil)
        end
      end

      context 'when remote' do
        let(:params) { { remote: true } }

        it 'returns only remote emoji' do
          expect(subject).to contain_exactly(custom_emoji_domain_a, custom_emoji_domain_b)
        end
      end

      context 'with by_domain' do
        let(:params) { { by_domain: 'a' } }

        it 'returns only emoji from the requested domain' do
          expect(subject).to contain_exactly(custom_emoji_domain_a)
        end
      end

      context 'when shortcode' do
        let(:params) { { shortcode: 'hoge' } }

        it 'matches the shortcode' do
          expect(subject).to contain_exactly(custom_emoji_domain_nil)
        end
      end

      context 'when some other case' do
        let(:params) { { else: 'else' } }

        it 'raises Mastodon::InvalidParameterError' do
          expect do
            subject
          end.to raise_error(Mastodon::InvalidParameterError, /Unknown filter: else/)
        end
      end
    end

    context 'when params without value' do
      let(:params) { { hoge: nil } }

      it 'returns emoji regardless of their domain' do
        expect(subject).to contain_exactly(custom_emoji_domain_a, custom_emoji_domain_b, custom_emoji_domain_nil)
      end
    end
  end
end
