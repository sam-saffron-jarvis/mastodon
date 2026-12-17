# frozen_string_literal: true

require 'rails_helper'

RSpec.describe REST::MarkerSerializer do
  subject do
    serialized_record_json(
      marker,
      described_class
    )
  end

  let(:marker) do
    NativeMarker::Marker.new(
      id: 1,
      last_read_id: 123,
      lock_version: 4,
      updated_at: Time.utc(2026, 3, 15, 12, 34, 56, 789_000).in_time_zone
    )
  end

  it 'serializes the retired model payload byte for byte' do
    expect(subject)
      .to eq(
        'last_read_id' => '123',
        'version' => 4,
        'updated_at' => '2026-03-15T12:34:56.789Z'
      )
  end

  context 'when updated_at is populated' do
    it 'parses as RFC 3339 datetime' do
      expect(subject)
        .to include(
          'updated_at' => match_api_datetime_format
        )
    end
  end
end
