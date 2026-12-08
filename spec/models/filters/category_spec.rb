# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Filters::Category do
  it { is_expected.to validate_length_of(:title).is_at_most(described_class::TITLE_LENGTH_LIMIT) }
  it { is_expected.to validate_presence_of(:context, :title) }
  it { is_expected.to_not allow_values([], %w(invalid)).for(:context) }
  it { is_expected.to allow_values(%w(home)).for(:context) }

  it 'strips and drops blank contexts without reordering them' do
    category = described_class.new(context: ['home', 'notifications', 'public    ', ''])

    expect(category.context).to eq(%w(home notifications public))
  end

  describe 'expiry' do
    let(:category) { described_class.new }

    before { freeze_time }

    it('has no duration without an expiry') { expect(category.expires_in).to be_nil }
    it('has no expiry by default') { expect(category).to_not be_expires }
    it('is not expired without an expiry') { expect(category).to_not be_expired }

    it 'has no form duration beyond the supported range' do
      category.expires_at = 10.days.from_now

      expect(category.expires_in).to be_nil
    end

    it 'chooses the applicable form duration without rounding the stored expiry', :aggregate_failures do
      category.expires_at = 20.minutes.from_now

      expect(category.expires_in).to eq(30.minutes)
      expect(category.expires_at).to eq(20.minutes.from_now)
    end

    it 'sets the exact relative expiry' do
      category.expires_in = 60

      expect(category.expires_at).to eq(60.seconds.from_now)
    end

    it 'clears an expiry for nil duration' do
      category.expires_in = 60
      category.expires_in = nil

      expect(category.expires_at).to be_nil
    end

    it 'clears an expiry for a blank duration' do
      category.expires_in = 60
      category.expires_in = ''

      expect(category.expires_at).to be_nil
    end

    it 'has an expiry when a timestamp is set' do
      category.expires_at = 3.days.from_now

      expect(category).to be_expires
    end

    it 'is expired after its timestamp' do
      category.expires_at = 1.minute.ago

      expect(category).to be_expired
    end

    it 'is not expired before its timestamp' do
      category.expires_at = 1.minute.from_now

      expect(category).to_not be_expired
    end
  end
end
