# frozen_string_literal: true

require 'rails_helper'

RSpec.describe TagFollow do
  describe 'value record' do
    subject(:record) { described_class.new(**attributes, account:, tag:) }

    let(:attributes) do
      { id: 42, account_id: 7, tag_id: 9,
        created_at: Time.utc(2026, 12, 8, 10, 0, Rational(123_456, 1_000_000)), updated_at: Time.utc(2026, 12, 8, 11) }
    end
    let(:account) { Fabricate(:account) }
    let(:tag) { Fabricate(:tag) }

    it 'keeps the typed columns like the table' do
      expect(record.id).to eq(42)
      expect(record.account_id).to eq(7)
      expect(record.tag_id).to eq(9)
      expect(record.created_at).to be_a(Time)
      expect(record.created_at.usec).to eq(123_456)
      expect(record.updated_at).to eq(Time.utc(2026, 12, 8, 11))
    end

    it 'keeps the associations it was built with' do
      expect(record.account).to eq(account)
      expect(record.tag).to eq(tag)
    end

    it 'supports the attribute readers Array#pluck and pagination helpers used in app code' do
      expect(record['id']).to eq(42)
      expect(record[:tag_id]).to eq(9)
      expect(record.attributes.keys).to eq(%w(id account_id tag_id created_at updated_at))
    end

    it 'compares by identity for persisted rows' do
      same = described_class.new(**attributes)
      unsaved = described_class.new(**attributes.merge(id: nil))

      expect(record).to eq(same)
      expect(record.hash).to eq(same.hash)
      expect(record).to_not eq(described_class.new(**attributes.merge(id: 43)))
      expect(unsaved).to_not eq(described_class.new(**attributes.merge(id: nil)))
    end

    it 'names itself for ActiveModel consumers' do
      expect(described_class.model_name.param_key).to eq('tag_follow')
    end

    it 'is not an ActiveRecord model and exposes no persistence API' do
      expect(described_class.ancestors).to_not include(ActiveRecord::Base)
      expect(ApplicationRecord.descendants).to_not include(described_class)
      expect(described_class).to_not respond_to(:where, :find_by, :create!, :insert_all!, :exists?)
      expect(record).to_not respond_to(:update!, :destroy!, :save)
    end
  end
end
