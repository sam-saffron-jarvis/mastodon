# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FollowRecommendationMutes do
  let(:account) { Fabricate(:remote_account) }
  let(:target) { Fabricate(:remote_account) }
  let(:cache_key) { "follow_recommendations/#{account.id}" }
  let(:target_cache_key) { "follow_recommendations/#{target.id}" }

  describe '.dismiss' do
    it 'binds bigint ids using the stock attribute cast and expires only the owner cache' do
      Rails.cache.write(cache_key, :cached)
      Rails.cache.write(target_cache_key, :cached)

      result = described_class.dismiss(account_id: account.id.to_s, target_account_id: "#{target.id}suffix")

      expect(result).to be_persisted
      expect(result.target_account_id).to eq(target.id)
      expect(Rails.cache.read(cache_key)).to be_nil
      expect(Rails.cache.read(target_cache_key)).to eq(:cached)
    end

    it 'validates duplicates per owner without invalidating the cache again' do
      dismiss
      Rails.cache.write(cache_key, :cached)

      result = dismiss

      expect(result).to_not be_persisted
      expect(result.errors.of_kind?(:target_account_id, :taken)).to be true
      expect(Rails.cache.read(cache_key)).to eq(:cached)
      expect(described_class.dismiss(account_id: Fabricate(:remote_account).id, target_account_id: target.id)).to be_persisted
    end

    [nil, '', 'missing', -1, (1 << 63).to_s, [1], { id: 1 }].each do |value|
      it "does not write or invalidate the cache for an absent target (#{value.inspect})" do
        Rails.cache.write(cache_key, :cached)

        result = described_class.dismiss(account_id: account.id, target_account_id: value)

        expect(result).to_not be_persisted
        expect(result.errors.of_kind?(:target_account, :blank)).to be true
        expect(Rails.cache.read(cache_key)).to eq(:cached)
      end
    end

    it 'requires both accounts and permits self-dismissal' do
      missing = described_class.dismiss(account_id: nil, target_account_id: nil)
      expect(missing.errors.attribute_names).to eq([:account, :target_account])
      expect(described_class.dismiss(account_id: account.id, target_account_id: account.id)).to be_persisted
    end

    it 'defers invalidation until the enclosing commit, not savepoint release' do
      target
      Rails.cache.write(cache_key, :cached)

      ApplicationRecord.transaction(requires_new: true) do
        ApplicationRecord.transaction(requires_new: true) { dismiss }
        expect(Rails.cache.read(cache_key)).to eq(:cached)
      end

      expect(Rails.cache.read(cache_key)).to be_nil
    end

    it 'discards invalidation and the row when the enclosing transaction rolls back' do
      target
      Rails.cache.write(cache_key, :cached)

      result = nil
      ApplicationRecord.transaction(requires_new: true) do
        ApplicationRecord.transaction(requires_new: true) { result = dismiss }
        raise ActiveRecord::Rollback
      end

      expect(result).to_not be_persisted
      expect(Rails.cache.read(cache_key)).to eq(:cached)
      expect(dismiss).to be_persisted
    end
  end

  def dismiss
    described_class.dismiss(account_id: account.id, target_account_id: target.id)
  end
end
