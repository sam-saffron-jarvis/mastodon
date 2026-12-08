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

  it 'chooses the applicable form duration and does not round the stored expiry' do
    freeze_time do
      category = described_class.new(expires_at: 20.minutes.from_now)

      expect(category.expires_in).to eq(30.minutes)
      expect(category).to_not be_expired
      category.expires_in = -1
      expect(category).to be_expired
      category.expires_in = ''
      expect(category.expires_at).to be_nil
      expect(category.expires_in).to be_nil
    end
  end
end
