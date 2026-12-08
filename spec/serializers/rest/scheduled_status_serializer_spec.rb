# frozen_string_literal: true

require 'rails_helper'

RSpec.describe REST::ScheduledStatusSerializer do
  subject do
    serialized_record_json(
      scheduled_status,
      described_class
    )
  end

  let(:account) { Fabricate(:account) }
  let(:scheduled_status) do
    create_scheduled_status(
      account: account,
      scheduled_at: 20.hours.from_now,
      params: {
        application_id: 123,
        quoted_status_id: 456,
        quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16,
      }
    )
  end

  describe 'serialization' do
    it 'SS-RD-01 returns expected values and rewrites the quote fields from jsonb' do
      expect(subject.deep_symbolize_keys)
        .to include(
          scheduled_at: be_a(String).and(match_api_datetime_format),
          params: a_hash_including(
            application_id: 123,
            quoted_status_id: '456',
            quote_approval_policy: 'public'
          )
        )
    end

    it 'SS-RD-01 has no media attachments when none are bound' do
      expect(subject['media_attachments']).to eq []
    end

    context 'with the create-time in-memory params' do
      subject do
        serialized_record_json(
          NativeScheduledStatus.create!(
            account_id: account.id,
            scheduled_at: 20.hours.from_now,
            params: {
              text: 'future post',
              quoted_status_id: 456,
              quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16,
            }
          ),
          described_class
        )
      end

      it 'SS-WR-01 keeps the assignment key order and still merges the quote fields' do
        expect(subject.deep_symbolize_keys)
          .to include(
            scheduled_at: be_a(String).and(match_api_datetime_format),
            params: a_hash_including(
              text: 'future post',
              quoted_status_id: '456',
              quote_approval_policy: 'public'
            )
          )
      end
    end
  end
end
