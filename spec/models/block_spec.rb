# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Block do
  describe 'relationship endpoints' do
    it 'requires a source account' do
      edge = described_class.new(target_account: Fabricate(:account))
      expect(edge).not_to be_valid
      expect(edge.errors[:account]).not_to be_empty
    end

    it 'requires a target account' do
      edge = described_class.new(account: Fabricate(:account))
      expect(edge).not_to be_valid
      expect(edge.errors[:target_account]).not_to be_empty
    end

    it 'does not expose an earlier account after changing the endpoint id' do
      edge = described_class.new(account: Fabricate(:account), target_account: Fabricate(:account))
      replacement = Fabricate(:account)
      edge.target_account_id = replacement.id
      expect(edge.target_account).to eq(replacement)
    end
  end

  describe '#local?' do
    it { is_expected.to_not be_local }
  end

  describe 'Callbacks' do
    describe 'Setting a URI' do
      context 'when URI exists' do
        subject { Fabricate.build :block, uri: 'https://uri/value' }

        it 'does not change' do
          expect { subject.save }
            .to not_change(subject, :uri)
        end
      end

      context 'when URI is blank' do
        subject { Fabricate.build :block, uri: nil }

        it 'populates the value' do
          expect { subject.save }
            .to change(subject, :uri).to(be_present)
        end
      end
    end
  end

  it 'returns the same persisted block when the pair is already blocked', :aggregate_failures do
    account = Fabricate(:account)
    target = Fabricate(:account)
    original = account.block!(target, uri: 'https://example.org/blocks/original')

    expect(account.block!(target, uri: 'https://example.org/blocks/repeated'))
      .to have_attributes(id: original.id, uri: original.uri)
    expect(Block.blocked_ids(account.id).size).to eq(1)
  end

  it 'does not remove a refreshed block when an obsolete federation URI is undone', :aggregate_failures do
    account = Fabricate(:remote_account)
    target = Fabricate(:account)
    original = account.block!(target, uri: 'https://example.org/blocks/original')
    receipt = 'https://example.org/blocks/new'
    Relationships::Blocks::Lifecycle.update_federation_uri!(original, receipt)

    expect(UnblockService.new.call(account, target, expected_block: original)).to be_nil
    expect(Relationships::Blocks::Lifecycle.find_pair(account, target)).to have_attributes(id: original.id, uri: receipt)
  end

  it 'removes blocking cache after creation' do
    account = Fabricate(:account)
    target_account = Fabricate(:account)
    Rails.cache.write("exclude_account_ids_for:#{account.id}", [])
    Rails.cache.write("exclude_account_ids_for:#{target_account.id}", [])

    described_class.create!(account: account, target_account: target_account)

    expect(Rails.cache.exist?("exclude_account_ids_for:#{account.id}")).to be false
    expect(Rails.cache.exist?("exclude_account_ids_for:#{target_account.id}")).to be false
  end

  it 'removes blocking cache after destruction' do
    account = Fabricate(:account)
    target_account = Fabricate(:account)
    block = described_class.create!(account: account, target_account: target_account)
    Rails.cache.write("exclude_account_ids_for:#{account.id}", [target_account.id])
    Rails.cache.write("exclude_account_ids_for:#{target_account.id}", [account.id])

    block.destroy!

    expect(Rails.cache.exist?("exclude_account_ids_for:#{account.id}")).to be false
    expect(Rails.cache.exist?("exclude_account_ids_for:#{target_account.id}")).to be false
  end
end
