# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UsernameBlock do
  describe '.alphabetical_page' do
    it 'returns only the requested page in username order with the full record count' do
      existing_count = described_class.count
      last = Fabricate(:username_block, username: '000-charlie')
      first = Fabricate(:username_block, username: '000-alpha')
      second = Fabricate(:username_block, username: '000-bravo')

      expect(described_class.alphabetical_page(page: 1, limit: 2).map(&:id)).to eq([first.id, second.id])

      next_page = described_class.alphabetical_page(page: 2, limit: 2)
      expect(next_page.first).to eq(last)
      expect(next_page.total_count).to eq(existing_count + 3)
    end
  end

  describe '.matches?' do
    context 'when there is an exact block' do
      before do
        Fabricate(:username_block, username: 'carriage', exact: true)
      end

      it 'returns true on exact match' do
        expect(described_class.matches?('carriage')).to be true
      end

      it 'returns true on case insensitive match' do
        expect(described_class.matches?('CaRRiagE')).to be true
      end

      it 'returns true on homoglyph match' do
        expect(described_class.matches?('c4rr14g3')).to be true
      end

      it 'returns false on partial match' do
        expect(described_class.matches?('foo_carriage')).to be false
      end

      it 'returns false on no match' do
        expect(described_class.matches?('foo')).to be false
      end
    end

    context 'when there is a partial block' do
      before do
        Fabricate(:username_block, username: 'carriage', exact: false)
      end

      it 'returns true on exact match' do
        expect(described_class.matches?('carriage')).to be true
      end

      it 'returns true on case insensitive match' do
        expect(described_class.matches?('CaRRiagE')).to be true
      end

      it 'returns true on homoglyph match' do
        expect(described_class.matches?('c4rr14g3')).to be true
      end

      it 'returns true on suffix match' do
        expect(described_class.matches?('foo_carriage')).to be true
      end

      it 'returns true on prefix match' do
        expect(described_class.matches?('carriage_foo')).to be true
      end

      it 'returns false on no match' do
        expect(described_class.matches?('foo')).to be false
      end
    end
  end
end
