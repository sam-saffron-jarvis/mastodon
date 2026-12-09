# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeMarker do
  include_context 'with API authentication', oauth_scopes: 'read:statuses write:statuses'

  describe 'retirement' do
    it 'keeps the timeline whitelist without the ActiveRecord model or association' do
      expect(described_class::TIMELINES).to eq(%w(home notifications))
      expect(Object.const_defined?(:Marker, false)).to be(false)
      expect(User.reflect_on_association(:markers)).to be_nil
    end
  end

  describe NativeMarker::Change do
    it 'casts like the bigint column' do
      expect(described_class.new('12abc').last_read_id).to eq(12)
      expect(described_class.new('abc').last_read_id).to eq(0)
      expect(described_class.new(true).last_read_id).to eq(1)
    end

    it 'rejects blank values and keeps the stock validation message', :aggregate_failures do
      expect(described_class.new('')).to_not be_valid
      expect(described_class.new(nil)).to_not be_valid

      expect { described_class.new(nil).validate! }
        .to raise_error(ActiveRecord::RecordInvalid, "Validation failed: Last read can't be blank")
    end

    it 'raises the column range error before any statement runs' do
      expect { described_class.new(2**63) }
        .to raise_error(ActiveModel::RangeError, /out of range for ActiveModel::Type::Integer with limit 8/)
    end

    it 'tracks the pre-cast value like Active Record dirty tracking', :aggregate_failures do
      expect(described_class.new('0').changed_from?(0)).to be(false)
      expect(described_class.new(0).changed_from?(0)).to be(false)
      expect(described_class.new('abc').changed_from?(0)).to be(true)
      expect(described_class.new('5').changed_from?(5)).to be(false)
      expect(described_class.new('5').changed_from?(10)).to be(true)
    end
  end

  describe '.index' do
    it 'returns owned rows keyed by timeline', :aggregate_failures do
      create_marker(user, timeline: 'home', last_read_id: 3, lock_version: 2)
      create_marker(Fabricate(:user), timeline: 'notifications', last_read_id: 9)

      rows = described_class.index(user, %w(home notifications))

      expect(rows.keys).to eq(%w(home))
      expect(rows['home']).to have_attributes(last_read_id: 3, lock_version: 2)
    end

    it 'accepts the scalar shapes stock accepted' do
      expect(described_class.index(user, [nil, '', 123, true, false])).to eq({})
    end

    it 'raises the stock TypeError for a nested structure' do
      nested = ActionController::Parameters.new('0' => 'home')

      expect { described_class.index(user, [nested]) }
        .to raise_error(TypeError, "can't cast ActionController::Parameters")
    end
  end

  describe '.notification_last_read_id' do
    it 'returns nil, zero and the stored value distinctly', :aggregate_failures do
      expect(described_class.notification_last_read_id(user)).to be_nil

      create_marker(user, timeline: 'notifications', last_read_id: 0)
      expect(described_class.notification_last_read_id(user)).to eq(0)

      create_marker(Fabricate(:user), timeline: 'home', last_read_id: 12)
      expect(described_class.notification_last_read_id(user)).to eq(0)

      ApplicationRecord.connection.execute("UPDATE markers SET last_read_id = 42 WHERE user_id = #{user.id} AND timeline = 'notifications'")
      expect(described_class.notification_last_read_id(user)).to eq(42)
    end
  end
end
