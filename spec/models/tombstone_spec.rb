# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Tombstone do
  describe '.find_or_create_by' do
    let(:uri) { 'https://elsewhere.example/objects/1' }
    let(:account) { Fabricate(:account, domain: 'elsewhere.example') }

    it 'returns validation errors instead of creating a tombstone with a missing account or URI', :aggregate_failures do
      missing_account = described_class.find_or_create_by(uri: uri, account_id: -1)
      missing_uri = described_class.find_or_create_by(account: account)

      expect(missing_account).not_to be_persisted
      expect(missing_account.errors.of_kind?(:account, :blank)).to be(true)
      expect(missing_uri).not_to be_persisted
      expect(missing_uri.errors.of_kind?(:uri, :blank)).to be(true)
      expect(described_class.exists?(uri: uri)).to be(false)
    end

    it 'records a moderator tombstone independently of an ordinary delete', :aggregate_failures do
      ordinary = described_class.find_or_create_by(uri: uri, account: account)
      moderated = described_class.find_or_create_by(uri: uri, account: account, by_moderator: true)
      other = Fabricate(:account)
      foreign = described_class.find_or_create_by(uri: uri, account: other, by_moderator: true)

      expect(ordinary.reload).to have_attributes(account: account, by_moderator: nil)
      expect(moderated.reload).to have_attributes(account: account, by_moderator: true)
      expect(described_class.find_or_create_by(uri: uri, account: account, by_moderator: true)).to eq(moderated)
      expect(described_class.find_or_create_by(uri: uri, account: account, by_moderator: nil)).to eq(ordinary)
      expect(described_class.each_for_account(account.id).to_a).to eq([ordinary, moderated])
      expect(described_class.each_for_account(other.id).to_a).to eq([foreign])
      expect(described_class.exists?(uri: uri)).to be(true)
    end
  end

  describe 'standalone writes', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'moves tombstones and clears only those belonging to the requested account', :aggregate_failures do
      account = Fabricate(:account)
      target = Fabricate(:account)
      other = Fabricate(:account)
      uri = 'https://elsewhere.example/note'

      moved, foreign = with_standalone_writer do |source|
        moved = described_class.find_or_create_by(uri: uri, account: account)
        foreign = described_class.find_or_create_by(uri: uri, account: other)
        expect(moved.account).to eq(account)

        moved.update_attribute(:account_id, target.id)
        expect(moved.account).to eq(target)
        expect(described_class.each_for_account(account.id).to_a).to be_empty
        expect(described_class.each_for_account(target.id).to_a).to eq([moved])

        source.transaction do
          described_class.delete_for_account(target.id)
          expect(described_class.exists?(moved.id)).to be(false)
          raise Mastodon::Persistence::Rollback
        end
        expect(described_class.exists?(moved.id)).to be(true)
        described_class.delete_for_account(target.id)
        [moved, foreign]
      end

      expect(described_class.exists?(moved.id)).to be(false)
      expect(described_class.find(foreign.id).account).to eq(other)
    end

    it 'can delete a single tombstone without removing other rows for the same account', :aggregate_failures do
      account = Fabricate(:account)
      first = Fabricate(:tombstone, account: account)
      second = Fabricate(:tombstone, account: account)

      with_standalone_writer { first.destroy! }

      expect(described_class.exists?(first.id)).to be(false)
      expect(described_class.exists?(second.id)).to be(true)
    end
  end
end
