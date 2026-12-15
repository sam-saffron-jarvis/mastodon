# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PublishScheduledStatusWorker do
  subject { described_class.new }

  let(:user) { Fabricate(:user) }
  let(:account) { user.account }

  describe 'perform' do
    context 'when the account is not disabled' do
      let(:quoted_status) { Fabricate(:status, account: account) }
      let(:thread) { Fabricate(:status, account: account) }
      let(:application) { Fabricate(:application) }
      let(:media) { Fabricate(:media_attachment, account: account) }
      let!(:scheduled_status) do
        create_scheduled_status(
          account: account,
          scheduled_at: 1.hour.from_now,
          params: {
            text: 'Hello world, future!',
            media_ids: [media.id.to_s],
            quoted_status_id: quoted_status.id.to_s,
            in_reply_to_id: thread.id.to_s,
            application_id: application.id.to_s,
            visibility: 'public',
          },
          media: [media]
        )
      end

      def published_statuses
        Status.account_feed_statuses(account.id, limit: 4).select { |status| status.text == 'Hello world, future!' }
      end

      it 'SS-WR-06 creates the status and removes the scheduled record and media link' do
        expect { subject.perform(scheduled_status.id) }
          .to change { published_statuses.size }.from(0).to(1)
          .and change { scheduled_status_count(account) }.from(1).to(0)

        status = published_statuses.sole

        expect(status.quote.quoted_status_id).to eq quoted_status.id
        expect(status.in_reply_to_id).to eq thread.id
        expect(status.application_id).to eq application.id
        expect(status.visibility).to eq 'public'
        expect(status.media_attachments.map(&:id)).to eq [media.id]
        expect(scheduled_status_row(scheduled_status.id)).to be_nil
      end

      it 'SS-WR-06 returns true and does nothing twice' do
        subject.perform(scheduled_status.id)

        expect { subject.perform(scheduled_status.id) }
          .to(not_change { published_statuses.size })
      end

      it 'SS-WR-06 swallows an invalid status' do
        invalid = create_scheduled_status(account: account, scheduled_at: 1.hour.from_now, params: { text: 'x' * 10_000 })

        expect(subject.perform(invalid.id)).to be(true)
        expect(Status.account_feed_statuses(account.id, limit: 3).map(&:text)).not_to include('x' * 10_000)
        expect(scheduled_status_row(invalid.id)).to be_nil
      end
    end

    context 'when the account is disabled' do
      let(:disabled_user) { Fabricate(:user, disabled: true) }
      let(:disabled_account) { disabled_user.account }
      let!(:scheduled_status) do
        create_scheduled_status(account: disabled_account, scheduled_at: 1.hour.from_now, params: { text: 'disabled probe' })
      end

      it 'SS-WR-06 does not create a status but removes the scheduled record' do
        expect(subject.perform(scheduled_status.id)).to be(true)
        expect(Status.kept_count_for_account(disabled_account.id)).to eq(0)
        expect(scheduled_status_row(scheduled_status.id)).to be_nil
      end
    end

    context 'when the row is missing' do
      it 'SS-WR-06 returns true like the stock rescue' do
        expect(subject.perform(999_999_999)).to be(true)
      end
    end
  end

  describe '#options_with_objects' do
    it 'SS-WR-06 replaces the serialized foreign keys with records' do
      quoted_status = Fabricate(:status)
      thread = Fabricate(:status)

      options = subject.options_with_objects(
        { 'quoted_status_id' => quoted_status.id.to_s, 'in_reply_to_id' => thread.id.to_s }.with_indifferent_access
      )

      expect(options).to include(quoted_status: quoted_status, thread: thread)
      expect(options.keys).to_not include(:quoted_status_id, :in_reply_to_id)
    end
  end
end
